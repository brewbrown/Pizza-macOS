# SPDX-License-Identifier: MPL-2.0
"""Exercise the packaged transaction in a fresh directory with a fake launchd."""
import os, subprocess, sys, tempfile, shutil
from pathlib import Path
assert os.getuid() != 0
previous=Path("Scripts/Migration/previous-session.txt").read_text().strip()
release=Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="pizza-pkg-") as tmp:
    root=Path(tmp)
    for name in ("PizzaControl","RemovePizzaControl"):
        subprocess.run(["pkgutil","--expand-full",release/(name+".pkg"),root/name],check=True)
    for scenario in ("previousActive","previousRemove","previousLink","new","replace","remove","active","busyOnStop","rollback","badHash","activeRemove","rollbackNew","missingPair","missingActive","partial","differentService","missingFailure"):
        work=root/scenario
        work.mkdir()
        pkg="RemovePizzaControl" if scenario in ("remove","activeRemove","previousRemove") else "PizzaControl"
        scripts=work/"scripts"
        shutil.copytree(root/pkg/"Scripts",scripts)
        unit=scripts/"postinstall"
        # Never invoke the original script or contact a real service.
        test=unit.read_text().replace("/private/var/db/","./").replace("/Library/","./")
        test=test.replace("launchctl ","mock_service ").replace('test "$(id -u)" = 0','test "$(id -u)" != 0')
        test=test.replace(' = 0 || exit 1',' = "$(id -u)" || exit 1').replace('stat -f %u "$folder")" = 0','stat -f %u "$folder")" = "$(id -u)"')
        test=test.replace(" -o root -g wheel","")
        assert all(x not in test for x in ["/private/","/Library/","launchctl","-o root","@MODE@"])
        mock='''
mock_service() {
    case "$1" in
        print)
            test -e running || return 1
            if test "$CASE" = differentService; then echo "program = unrelated"; else echo "program = $bin"; fi
            ;;
        bootout)
            rm running
            if test "$CASE" = busyOnStop; then touch local.pizza.session/session.json; fi ;;
        bootstrap)
            if test "$CASE" = rollback || test "$CASE" = rollbackNew || test "$CASE" = missingFailure; then
                if ! grep -qx old "$3"; then return 1; fi
            fi
            touch running ;;
        *) return 1 ;;
    esac
}
'''
        fixture=work/"fixture"
        bin=work/"PrivilegedHelperTools/local.pizza.control"
        plist=work/"LaunchDaemons/local.pizza.control.plist"
        journal=work/"local.pizza.session/session.json"
        old=work/previous/"session.json"
        old.parent.mkdir()
        if scenario in ("previousActive","previousRemove"):old.write_text("observing")
        if scenario=="previousLink":old.symlink_to("missing")
        running=work/"running"
        for item in (bin,plist,journal): item.parent.mkdir()
        if scenario not in ("new","rollbackNew"):
            for item in (bin,plist,running): item.write_text("old\n")
        if scenario in ("missingPair","missingActive","differentService","missingFailure"):
            bin.unlink()
            plist.unlink()
        if scenario=="partial": plist.unlink()
        if scenario in ("active","activeRemove","missingActive"): journal.touch()
        if scenario=="badHash": (scripts/"helper").write_text("broken")
        fixture.write_text((mock+test).replace('here=$(cd "$(dirname "$0")" && pwd -P)','here="$PWD/scripts"'))
        r=subprocess.run(["/bin/sh",fixture,"a","b","/"],cwd=work,env=dict(os.environ,CASE=scenario),capture_output=True)
        assert (r.returncode==0)==(scenario in ("new","replace","remove","missingPair")), (scenario,r.stderr)
        if scenario in ("missingActive","differentService"):
            assert running.exists() and not bin.exists() and not plist.exists()
        elif scenario=="partial":
            assert running.exists() and bin.read_text()=="old\n" and not plist.exists()
        elif scenario in ("remove","rollbackNew","missingFailure"):
            assert not any(x.exists() for x in (bin,plist,running))
        elif scenario in ("new","replace","missingPair"):
            assert running.exists() and bin.read_bytes()==(scripts/"helper").read_bytes() and plist.read_bytes()==(scripts/"service.plist").read_bytes()
        else:
            assert running.exists() and bin.read_text()==plist.read_text()=="old\n"
        if scenario in ("previousActive","previousRemove"):assert old.read_text()=="observing"
        if scenario=="previousLink":assert old.is_symlink()
        assert journal.exists()==(scenario in ("active","activeRemove","busyOnStop","missingActive"))
        print("PASS",scenario)
