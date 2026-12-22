# SPDX-License-Identifier: MPL-2.0
"""Run the actual ticket script and supervisor against disposable fixtures only."""
from pathlib import Path
import json,os,plistlib,subprocess,sys,tempfile,uuid
assert os.getuid()!=0
out=Path(sys.argv[1]).resolve()

def run_supervisor(d,old,build,cases):
    # Exercise the production transfer handlers. Redirect ticket IO to this
    # non-root sandbox and substitute identity and watch calls, not charge logic.
    source=Path('Native/UpdateTransfer.swift').read_text()
    source=source.replace('UpdateTicket.directory','Fixture.directory').replace('UpdateTicket.active','Fixture.live').replace('UpdateTicket.pending','Fixture.pending').replace('UpdateTicket.read(', 'Fixture.readTicket(')
    assert 'UpdateTicket.directory' not in source and '/private/' not in source
    (d/'UpdateTransfer.swift').write_text(source)
    # Inject host readings only into a disposable copy. Keep the production
    # authorization checks, recovery policy and boot identity intact.
    supervisor=Path('Native/ChargeSupervisor.swift').read_text()
    for original, simulated in [
        ('SessionInput.supported', 'Fixture.supported'),
        ('ChargePlatform.build', 'Fixture.build'),
        ('ChargePlatform.firmware', 'Fixture.firmware'),
    ]:
        assert original in supervisor, original
        supervisor=supervisor.replace(original, simulated)
    (d/'ChargeSupervisor.swift').write_text(supervisor)
    binary=d/'test'
    # Match PizzaCore even when the host compiler defaults to macOS 26.0.
    subprocess.run(['xcrun','swiftc','-target','arm64-apple-macosx26.4','-parse-as-library','-module-cache-path',out/'modules','-I','Sources/PizzaSignals/include','-I',out,'-L',out,'-lPizzaCore',out/'Signals.o','-import-objc-header','Native/OwnerEvents.h','Scripts/check-supervisor.swift',d/'ChargeSupervisor.swift',d/'UpdateTransfer.swift','-o',binary],check=True)
    for case in cases:
        with tempfile.TemporaryDirectory(dir=d) as scratch:
            subprocess.run([binary,case],cwd=scratch,env=dict(os.environ,PIZZA_CLIENT_HASH=old,PIZZA_CLIENT_BUILD=str(build)),check=True,timeout=22)

if sys.argv[2]=='--stage1':
    with tempfile.TemporaryDirectory(prefix="pizza-supervisor-") as folder:
        run_supervisor(Path(folder),'a'*40,1,('unsupported','refuse','normal','kill','external','boot50','boot80'))
    sys.exit(0)

release=Path(sys.argv[2]).resolve()
with tempfile.TemporaryDirectory(prefix="pizza-live-") as folder:
    d=Path(folder)
    for name in ('PizzaUpdate','PizzaControl'):
        subprocess.run(['pkgutil','--expand-full',release/(name+'.pkg'),d/name],check=True)
    template=plistlib.loads((d/'PizzaControl/Scripts/service.plist').read_bytes())
    env=template['EnvironmentVariables']
    pin=env['PIZZA_CLIENT_HASH']
    proto=int(env['PIZZA_PROTOCOL'])
    build=int(env['PIZZA_CLIENT_BUILD'])
    old='a'*40
    raw=(d/'PizzaUpdate/Scripts/postinstall').read_text()
    raw=raw.replace('/private/var/db/local.pizza.session',str(d)).replace('/Library/LaunchDaemons/local.pizza.control.plist',str(d/'service.plist'))
    raw=raw.replace(' = 0',' = '+str(os.getuid()))
    assert '/private/var/' not in raw and '/Library/' not in raw and 'launchctl ' not in raw
    (d/'approve').write_text(raw)
    os.chmod(d,0o755)
    for case in ['ok','older','different','previousProtocol','busy','second']:
        env.update(PIZZA_CLIENT_BUILD=str(build-1),PIZZA_CLIENT_HASH=old)
        env["PIZZA_PROTOCOL"]=str(proto-1 if case=="previousProtocol" else proto)
        if case=='older':env['PIZZA_CLIENT_BUILD']=str(build)
        sid=str(uuid.uuid4()).upper()
        record={'id':sid,'phase':'observing' if case!='busy' else 'restoring',
                'protection':{'revision':proto if case!='different' else proto-1}}
        (d/'session.json').write_text(json.dumps(record))
        (d/'service.plist').write_bytes(plistlib.dumps(template))
        for f in ('service.plist','session.json'): os.chmod(d/f,0o644)
        prior=old
        if case=='second':
            prior='b'*40
            (d/'client.active').write_text(f'{old} {old} {prior} {sid} {build-1}')
            os.chmod(d/'client.active',0o644)
        r=subprocess.run(['/bin/sh',d/'approve','a','b','/'],capture_output=True)
        assert (r.returncode==0)==(case in ('ok','second')),(case,r.stderr)
        if r.returncode==0:
            assert (d/'client.pending').read_text()==f'{old} {prior} {pin} {sid} {build}'
            (d/'client.pending').unlink()
        assert not (d/'client.pending').exists()
        assert json.loads((d/'session.json').read_text())==record
        print('PASS approval',case,flush=True)
    run_supervisor(d,old,build,('success','reject','rollback','normal','crash','refuse','boot50','boot80','external'))
