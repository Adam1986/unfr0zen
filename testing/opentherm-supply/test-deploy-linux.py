#!/usr/bin/env python3
import gzip
import hashlib
import io
import struct
import tarfile
import unittest
from deploy_linux import parse, apply, decompress, native_archive, preflight_command

class JournalTests(unittest.TestCase):
    def setUp(self):
        self.stock=b"abcd"
        self.target=b"aXcd!!"
        self.raw=(b"UFP1"+struct.pack("<II",4,6)+hashlib.sha256(self.stock).digest()
                     +hashlib.sha256(self.target).digest()+struct.pack("<I",2)
                     +struct.pack("<III",1,1,1)+b"bX"+struct.pack("<III",4,0,2)+b"!!")

    def test_roundtrip(self):
        raw=self.raw
        self.assertEqual(decompress(gzip.compress(raw)),raw)
        j=parse(raw)
        self.assertEqual(apply(self.stock,j),self.target)
        self.assertEqual(apply(self.target,j,True),self.stock)
        self.assertEqual(j[-1][0],(1,b"b",b"X"))

    def test_invalid(self):
        for invalid in (self.raw+b"x",self.raw[:-1],b"wrong",self.raw[:80]+struct.pack("<III",99,1,1)+self.raw[92:]):
            with self.assertRaises(ValueError):
                parse(invalid)
        with self.assertRaises(ValueError):
            apply(b"wxyz",parse(self.raw))

    def test_native_archive(self):
        def archive(entries):
            out=io.BytesIO()
            with tarfile.open(fileobj=out,mode="w") as tar:
                for name,data in entries:
                    item=tarfile.TarInfo(name); item.size=len(data)
                    tar.addfile(item,io.BytesIO(data))
            return out.getvalue()
        entries=[("nestlabs/sbin/nlclient",b"native"),("etc/unfr0zen/nlclient.undo.gz",b"journal")]
        self.assertEqual(native_archive(archive(entries)),(b"native",b"journal"))
        for bad in (entries[:1],entries+[entries[0]],entries+[("../unsafe",b"x")]):
            with self.assertRaises(ValueError):
                native_archive(archive(bad))

    def test_preflight_shell(self):
        import subprocess
        subprocess.run(["sh","-n","-c",preflight_command()],check=True)

if __name__=="__main__":
    unittest.main()
