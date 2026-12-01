#!/usr/bin/env python3
"""Exact reviewed 6.4-8 ARM native builder; no proprietary bytes are bundled.
Restricted port of the Rust linker and builder for the no-options,
cloud-blocked profile. Profile contains addresses and ABI constants only.
"""
import hashlib
import json
import struct
from pathlib import Path

PROFILE = json.loads(Path(__file__).with_name("native-profile.json").read_text(encoding="utf-8"))
STOCK, INSTALLED, MANAGED, RAW = (PROFILE[k] for k in ("stock","installed","managed","raw_journal"))
EXTERNALS = PROFILE["externals"]

def require(ok, msg):
    if not ok:
        raise ValueError(msg)

def sha(b): return hashlib.sha256(b).hexdigest()
def u16(b, o): return struct.unpack_from('<H', b, o)[0]
def u32(b, o): return struct.unpack_from('<I', b, o)[0]
def put(b, o, v): struct.pack_into('<I', b, o, v & 0xffffffff)
def align(x, a):
    a = max(a, 1)
    require(a <= 0x10000 and not a & (a-1), 'unsupported alignment')
    return (x+a-1) & -a

def cstr(b, o):
    end = b.find(b'\0', o)
    require(0 <= o <= end, 'invalid ELF string')
    return b[o:end].decode('ascii')

def sections(obj):
    require(obj[:7] == b'\x7fELF\x01\x01\x01' and u16(obj,16)==1 and u16(obj,18)==40,
            'expected ARM ELF32 relocatable object')
    off, stride, count, names = u32(obj,32),u16(obj,46),u16(obj,48),u16(obj,50)
    require(stride==40 and 0<names<count and off+stride*count<=len(obj), 'invalid section table')
    ss = [struct.unpack_from('<10I',obj,off+i*stride) for i in range(count)]
    def contents(s):
        require(s[4]+s[5]<=len(obj), 'section exceeds object')
        return obj[s[4]:s[4]+s[5]]
    strings = contents(ss[names])
    return [(cstr(strings,s[0]),s,contents(s) if s[1]!=8 else b'') for s in ss]

def link(obj,address):
    ss=sections(obj); out=bytearray(); offsets={}
    for prefix in ('.text','.rodata'):
        group=[(i,s,data) for i,(name,s,data) in enumerate(ss) if name.startswith(prefix)]
        out.extend(b'\0'*(align(len(out),max((s[8] for _,s,_ in group),default=1))-len(out)))
        for i,s,data in group:
            require(s[1]==1 and not s[2]&1 and s[5]<=1<<20,'unsupported payload section')
            out.extend(b'\0'*(align(len(out),s[8])-len(out)))
            offsets[i]=len(out);out.extend(data)
    for i,(name,s,_) in enumerate(ss):
        require(not (s[5] and s[2]&2 and i not in offsets and not name.startswith(('.ARM.exidx','.ARM.extab'))),'unsupported allocated section')
    require(out and address+len(out)<1<<32,'invalid payload range')
    si=next(i for i,(name,_,_) in enumerate(ss) if name=='.symtab')
    _,table,symdata=ss[si];strings=ss[table[6]][2]
    require(len(symdata)%16==0,'invalid symbol table')
    values=[]; symbols={}
    for o in range(0,len(symdata),16):
        name=cstr(strings,u32(symdata,o));value=u32(symdata,o+4);section=u16(symdata,o+14)
        if section==0:
            require(not name or name in EXTERNALS,'unresolved symbol '+name)
            value=EXTERNALS[name] if name else 0
        elif section==0xfff1: pass
        elif section in offsets:
            require(value<=ss[section][1][5],'symbol outside section')
            value+=address+offsets[section]
        else: values.append(None);continue
        values.append(value)
        if name and not name.startswith('.L'): symbols[name]=value
    for _,s,data in ss:
        if s[1] not in (4,9) or s[7] not in offsets: continue
        require(s[1]==9 and s[6]==si and len(data)%8==0,'unsupported relocation table')
        for rel,info in struct.iter_unpack('<II',data):
            require(rel+4<=ss[s[7]][1][5] and info>>8<len(values),'relocation exceeds section')
            sym=values[info>>8];require(sym is not None,'discarded relocation symbol')
            at=offsets[s[7]]+rel;old=u32(out,at);place=address+at;kind=info&255
            if kind==2: value=sym+old
            elif kind==3: value=sym+old-place
            elif kind in (28,29):
                require(old&0x0e000000==0x0a000000 and not sym&3,'unsupported branch relocation')
                add=(old&0xffffff)*4
                if add>=1<<25:add-=1<<26
                delta=sym+add-place
                require(not delta&3 and -(1<<25)<=delta<1<<25,'branch relocation out of range')
                value=(old&0xff000000)|((delta>>2)&0xffffff)
            else: raise ValueError('unsupported ARM relocation '+str(kind))
            put(out,at,value)
    require(address<=symbols['custom_factory']<address+len(out),'factory outside payload')
    return bytes(out),symbols

def build(stock,obj,managed=True):
    require(sha(stock)==STOCK,'unsupported stock firmware')
    prefix='managed' if managed else 'normal'
    require(sha(obj)==PROFILE[prefix+'_object'],'unreviewed native object')
    require(stock[:7]==b'\x7fELF\x01\x01\x01' and u16(stock,18)==40,'invalid stock ELF')
    phoff,stride,count=u32(stock,28),u16(stock,42),u16(stock,44)
    require(stride==32 and count>0 and phoff+stride*count<=len(stock),'invalid program headers')
    headers=[struct.unpack_from('<8I',stock,phoff+i*stride) for i in range(count)]
    loads=[h for h in headers if h[0]==1]
    def off(addr):
        hits=[h[1]+addr-h[2] for h in loads if h[2]<=addr<h[2]+h[4]]
        require(len(hits)==1,'invalid stock virtual address')
        return hits[0]
    address=align(max(h[2]+h[5] for h in loads),0x10000)
    require(address==PROFILE['payload_address'],'unexpected payload address')
    offset=align(len(stock),0x10000)
    linked,symbols=link(obj,address)
    require(sha(linked)==PROFILE[prefix+'_payload'],'linked payload mismatch')
    out=bytearray(stock)
    def branch(at,target,opcode):
        delta=target-at-8
        require(not delta&3 and -(1<<25)<=delta<1<<25,'stock branch out of range')
        put(out,off(at),opcode|((delta>>2)&0xffffff))
    for at in PROFILE['factories']: branch(at,symbols['custom_factory'],0xea000000)
    branch(PROFILE['menu_call'],symbols['custom_menu_lookup'],0xeb000000)
    for bucket,at in PROFILE['commit_slots'].items(): put(out,off(at),symbols['custom_'+bucket+'_commit'])
    branch(PROFILE['swap_call'],symbols['custom_swap'],0xeb000000)
    # Derive the menu pointers from the local stock image, never from a recipe.
    at=off(PROFILE['menu_address']); pointers=[u32(stock,at+4*i) for i in range(PROFILE['menu_count'])]
    names=[cstr(stock,off(p)) for p in pointers]
    hosts={'account','update','proinfoscreen','templock'}
    require(names[0]==names[-1]=='temperature' and all(names.count(h)==1 for h in hosts),'unexpected settings menu')
    retained=[p for p,n in zip(pointers,names) if n not in hosts]
    for i,p in enumerate(retained+[retained[-1]]*(len(pointers)-len(retained))): put(out,at+4*i,p)
    bound=off(PROFILE['menu_bound']);put(out,bound,(u32(stock,bound)&~0xfff)|len(retained)*4)
    # Preserve the reviewed cloud-blocked profile using the public URL edit.
    old=b'http://clients3.google.com/generate_204\0';new=b'http://cp.cloudflare.com/generate_204\0\0\0'
    require(out.count(old)==1 and out.count(new)==0 and len(old)==len(new),'unexpected internet check URL')
    at=out.index(old);out[at:at+len(old)]=new
    out.extend(b'\0'*(offset-len(out)));out.extend(linked)
    require(sum(h[0]==4 for h in headers)==1,'unexpected PT_NOTE count')
    headers=[h for h in headers if h[0]!=4]+[(1,offset,address,address,len(linked),len(linked),5,0x10000)]
    for i,h in enumerate(headers): struct.pack_into('<8I',out,phoff+i*stride,*h)
    result=bytes(out)
    require(sha(result)==(MANAGED if managed else INSTALLED),'generated native image checksum mismatch')
    return result

def journal(stock,output):
    require(sha(stock)==STOCK and sha(output)==MANAGED,'unexpected journal inputs')
    edits=[];pos=0
    while pos<len(stock):
        if stock[pos]==output[pos]:pos+=1;continue
        start=pos
        while pos<len(stock) and stock[pos]!=output[pos]:pos+=1
        edits.append((start,stock[start:pos],output[start:pos]))
    edits.append((len(stock),b'',output[len(stock):]))
    raw=bytearray(b'UFP1'+struct.pack('<II',len(stock),len(output))+bytes.fromhex(STOCK+MANAGED)+struct.pack('<I',len(edits)))
    for o,a,b in edits: raw.extend(struct.pack('<III',o,len(a),len(b))+a+b)
    require(sha(raw)==RAW,'generated journal checksum mismatch')
    return bytes(raw)

def verify_objects(normal,managed):
    for prefix,obj in (('normal',normal),('managed',managed)):
        require(sha(obj)==PROFILE[prefix+'_object'],'unreviewed '+prefix+' object')
        linked,_=link(obj,PROFILE['payload_address'])
        require(sha(linked)==PROFILE[prefix+'_payload'],'linked '+prefix+' payload mismatch')

if __name__ == '__main__':
    import argparse
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('normal',type=Path)
    p.add_argument('managed',type=Path)
    a=p.parse_args()
    verify_objects(a.normal.read_bytes(),a.managed.read_bytes())
    print('Both reviewed native objects and linked payloads verified.')
