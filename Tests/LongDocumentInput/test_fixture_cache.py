import json, pathlib, subprocess, sys, tempfile, unittest

SCRIPT='Tests/LongDocumentInput/fixture_cache.py'

class Cache(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(prefix='hanq-cache-test-')
        self.root=pathlib.Path(self.tmp.name)
    def tearDown(self):self.tmp.cleanup()
    def run_cache(self,*args):
        return subprocess.run([sys.executable,SCRIPT,*map(str,args)],capture_output=True,text=True)
    def stage(self,mode):
        self.assertEqual(self.run_cache('freeze',self.root,mode).returncode,0)
        for file in ['LongDocument.app/Contents/MacOS/LongDocument','LongDocument.app/Contents/Info.plist','sender','source-control']:
            p=self.root/file;p.parent.mkdir(parents=True,exist_ok=True);p.write_text('synthetic cache bytes')
    def test_modes_are_frozen_and_copied(self):
        for mode in ['default','optimized']:
            self.stage(mode)
            self.assertEqual(self.run_cache('create',self.root,mode).returncode,0)
            manifest=json.loads((self.root/'fixture-manifest.json').read_text())
            self.assertEqual(manifest['mode'],mode)
            self.assertEqual(manifest['swiftOptimization'],['-O','-whole-module-optimization'] if mode=='optimized' else ['-Onone'])
            self.assertEqual(self.run_cache('copy',self.root,self.root/('copy-'+mode)).returncode,0)
    def test_changed_mode_rejected(self):
        self.stage('default');self.assertNotEqual(self.run_cache('create',self.root,'optimized').returncode,0)
    def test_changed_binary_rejected(self):
        self.stage('optimized');self.assertEqual(self.run_cache('create',self.root,'optimized').returncode,0)
        (self.root/'sender').write_text('changed')
        self.assertNotEqual(self.run_cache('copy',self.root,self.root/'copy').returncode,0)
    def test_inconsistent_metadata_rejected(self):
        self.stage('optimized');self.assertEqual(self.run_cache('create',self.root,'optimized').returncode,0)
        p=self.root/'fixture-manifest.json';d=json.loads(p.read_text());d['swiftOptimization']=[];p.write_text(json.dumps(d))
        self.assertNotEqual(self.run_cache('copy',self.root,self.root/'copy').returncode,0)

if __name__=='__main__':unittest.main()
