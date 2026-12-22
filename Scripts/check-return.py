# SPDX-License-Identifier: MPL-2.0
"""Run the owner and return worker in two isolated processes. No power bridge."""
import os, tempfile, time, subprocess, signal, sys, shutil
from pathlib import Path
assert os.getuid()!=0
p=Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="pizza-return-") as tmp:
    base=Path(tmp)
    app=base/"Pizza.app"
    owner=app/"Contents/MacOS/PizzaMenu"
    worker=app/"Contents/Helpers/PizzaReturn"
    owner.parent.mkdir(parents=True)
    worker.parent.mkdir()
    (app/"Contents/Info.plist").write_text('''<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.pizza.fixture</string>
<key>CFBundleExecutable</key><string>PizzaMenu</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>''')
    source=Path("Native/PizzaPower.m").read_text()
    bridge=source[source.index("static PizzaBundleEvents lease"):source.index("int PizzaReturnSnapshot(")]
    bridge="int PizzaUserReady(void){return 1;}\n"+bridge
    c=base/"test.c"
    c.write_text('''#include "TopUpBridge.h"
#include "OwnerEvents.h"
#include <stdio.h>
#include <stdlib.h>
''' + bridge + '''
int PizzaReturnSnapshot(int *mask) {
    *mask=31<<8;
    FILE *f=fopen("level","r"); int v=0;
    if(f){fscanf(f,"%d",&v);fclose(f);}return v;
}
int PizzaReturnWrite(int n) {
    int mask;
    if(PizzaReturnSnapshot(&mask)!=100)return 2;
    FILE *f=fopen("level","w"); fprintf(f,"%d",n);fclose(f);
    f=fopen("writes","a");fprintf(f,"%d\\n",n);fclose(f);return 0;
}
''')
    subprocess.run(["xcrun","clang","-target","arm64-apple-macosx26.4","-I","Native","-c",c,"-o",base/"stub.o"],check=True)
    share='''
import Foundation
import Darwin
import PizzaCore
let fixtureJournal=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appending(path:"journal.json")
func fixtureNotice(_ state:TopUpRecovery.Notice.State, prior:Int) throws {
    try state.rawValue.write(toFile:"notice",atomically:true,encoding:.utf8)
}
func registration()->PowerRegistration {
    var mask:Int32=0
    return .limit(Int(PizzaReturnSnapshot(&mask)))
}
'''
    swift=Path("Native/PizzaReturn.swift").read_text()
    swift=swift.replace('TopUpRecovery.journal','fixtureJournal').replace('TopUpRecovery.Notice.save','fixtureNotice')
    swift=swift.replace('ChargePlatform.compatible','true').replace('SessionJournal.inspect() == .absent','true')
    swift=swift.replace('registration:.read(),full:.read()','registration:registration(),full:.notObserved')
    swift=swift.replace('PowerRegistration.read()','registration()').replace('ChargeConflict.detect { _ in false }','Optional<String>.none')
    assert 'TopUpRecovery.journal' not in swift and '.save(' not in swift and '.read()' not in swift
    common=["xcrun","swiftc","-parse-as-library","-swift-version","6","-target","arm64-apple-macosx26.4",
        "-module-cache-path",p/"modules","-I","Sources/PizzaSignals/include","-I",p,"-L",p,"-lPizzaCore",
        p/"Signals.o",base/"stub.o","-import-objc-header","Native/TopUpBridge.h","-DPIZZA_NATIVE"]
    (base/"Return.swift").write_text(share+swift)
    subprocess.run(common+[base/"Return.swift","-o",worker],check=True)
    (base/"Owner.swift").write_text(share+'''
struct Power: LimitDriver {
    func discover() throws -> LimitCatalog { try LimitCatalog(native:[80,85,90,95,100],experimental:true) }
    func read(_ catalog:LimitCatalog)throws->Int { var m:Int32=0; return Int(PizzaReturnSnapshot(&m)) }
    func write(_ n:Int,expecting:Int,using:LimitCatalog)throws {
        try String(n).write(toFile:"level",atomically:true,encoding:.utf8)
    }
}
@main enum Owner {
    @MainActor static func main() async throws {
        let mode=CommandLine.arguments[1]
        let c=LimitController(driver:Power(),storeURL:fixtureJournal){_ in }
        _=try await c.connect(c.discover())
        _=try await c.apply(90)
        let watch=TopUpWatch()
        let end=Date().addingTimeInterval(mode=="timeout" ? 2 : 60)
        let token=try await watch.arm(prior:90,until:end) {}
        _=try await c.startTopUp(expiresAt:end,requestID:token)
        if mode=="manual" {
            _=try await c.endTopUp(automatically:true)
            watch.stop()
        } else if mode=="external" {
            try "95".write(toFile:"level",atomically:true,encoding:.utf8)
        } else if mode=="kill" { kill(getpid(),SIGKILL) }
        else if mode=="move" || mode=="timeout" {
            if mode=="move" { try FileManager.default.moveItem(atPath:"Pizza.app",toPath:"Old.app") }
            for _ in 0..<70 {
                if (try? String(contentsOfFile:"notice",encoding:.utf8)) == "restored" { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            precondition(!watch.active || (try? String(contentsOfFile:"notice",encoding:.utf8))=="restored")
        }
        withExtendedLifetime(watch) {}
    }
}
''')
    subprocess.run(common+[base/"Owner.swift","Sources/PizzaMenu/TopUpWatch.swift","-o",owner],check=True)
    for mode in ("kill","normal","move","timeout","external","manual"):
        for name in ("journal.json","writes","notice"): (base/name).unlink(missing_ok=True)
        (base/"level").write_text("80")
        result=subprocess.run([owner,mode],cwd=base,timeout=18)
        assert result.returncode==(-signal.SIGKILL if mode=="kill" else 0),(mode,result.returncode)
        if mode=="move": (base/"Old.app").rename(app)
        expected={"manual":"","external":"external"}.get(mode,"restored")
        for _ in range(80):
            actual=(base/"notice").read_text() if (base/"notice").exists() else ""
            if actual==expected: break
            time.sleep(.1)
        level=(base/"level").read_text()
        writes=(base/"writes").read_text() if (base/"writes").exists() else ""
        assert (actual,level,writes)==(expected,"95" if mode=="external" else "90","90\n" if expected=="restored" else ""),(mode,actual,level,writes)
        print("PASS",mode,"final",level,"worker writes",len(writes.splitlines()),flush=True)
