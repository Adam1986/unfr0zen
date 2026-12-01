#!/usr/bin/env python3
import gzip
import hashlib
import io
import struct
import tarfile
import unittest
from deploy_linux import parse, apply, materialize_recipe, decompress, native_archive, preflight_command

class RecipeTests(unittest.TestCase):
    def setUp(self):
        self.stock=b"abcd"
        self.target=b"aXcd!!"
        self.recipe=(b"UFR1"+struct.pack("<II",4,6)+hashlib.sha256(self.stock).digest()
                     +hashlib.sha256(self.target).digest()+struct.pack("<I",2)
                     +struct.pack("<III",1,1,1)+b"X"+struct.pack("<III",4,0,2)+b"!!")

    def test_roundtrip(self):
        raw=materialize_recipe(self.stock,self.recipe)
        self.assertEqual(decompress(gzip.compress(raw)),raw)
        j=parse(raw)
        self.assertEqual(apply(self.stock,j),self.target)
        self.assertEqual(apply(self.target,j,True),self.stock)
        self.assertEqual(j[-1][0],(1,b"b",b"X"))

    def test_invalid(self):
        for invalid in (self.recipe+b"x",self.recipe[:-1],b"wrong",self.recipe[:80]+struct.pack("<III",99,1,1)+self.recipe[92:]):
            with self.assertRaises(ValueError):
                materialize_recipe(self.stock,invalid)
        with self.assertRaises(ValueError):
            materialize_recipe(b"wxyz",self.recipe)
        with self.assertRaises(ValueError):
            apply(b"wxyz",parse(materialize_recipe(self.stock,self.recipe)))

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
