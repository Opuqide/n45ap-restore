#!/bin/bash
# Device-free tests, using synthetic IPSWs. Never starts a restore.
set -u
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; bad=0

make_ipsw() {
    local d="$T/$1.d"
    mkdir -p "$d/Firmware/dfu" "$d/Firmware/all_flash/all_flash.n45ap.production"
    cat > "$d/Restore.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>FirmwareDirectory</key><string>Firmware</string>
<key>ProductBuildVersion</key><string>4A102</string><key>ProductVersion</key><string>1.1.4</string>
<key>ProductType</key><string>iPod1,1</string>
<key>RestoreKernelCaches</key><dict><key>Release</key><string>kernelcache.restore</string></dict>
<key>RestoreRamDisks</key><dict><key>User</key><string>ramdisk.dmg</string></dict>
<key>SystemRestoreImages</key><dict><key>User</key><string>system.dmg</string></dict>
</dict></plist>
P
    touch "$d/kernelcache.restore" "$d/ramdisk.dmg" "$d/system.dmg"
    printf 8900 > "$d/Firmware/dfu/WTF.s5l8900xall.RELEASE.dfu"
    printf 8900 > "$d/Firmware/dfu/iBSS.n45ap.RELEASE.dfu"
    printf 'LLB.img2\nDeviceTree.n45ap.img2\n' > "$d/Firmware/all_flash/all_flash.n45ap.production/manifest"
    touch "$d/Firmware/all_flash/all_flash.n45ap.production/"{LLB.img2,DeviceTree.n45ap.img2}
}
zip_ipsw() { (cd "$T/$1.d" && zip -qr "$T/$1.ipsw" .); }

# expect NAME PATTERN ARGS...   (every case here must exit non-zero)
expect() {
    local name=$1 pattern=$2 out rc; shift 2
    out=$(./restore114 "$@" 2>&1 </dev/null); rc=$?
    if [ $rc -ne 0 ] && grep -qE "$pattern" <<<"$out"; then echo "ok   $name"; pass=$((pass+1))
    else echo "FAIL $name (exit $rc)"; sed 's/^/     /' <<<"$out"; bad=$((bad+1)); fi
}

if otool -L restore114 | grep -q 'MobileDevice.sdk/.*/MobileDevice '; then
    echo "ok   links to the SDK's framework"; pass=$((pass+1))
else echo "FAIL links to the SDK's framework"; bad=$((bad+1)); fi

make_ipsw good; zip_ipsw good
make_ipsw nowtf; rm "$T/nowtf.d/Firmware/dfu/WTF.s5l8900xall.RELEASE.dfu"; zip_ipsw nowtf
make_ipsw norfile; rm "$T/norfile.d/Firmware/all_flash/all_flash.n45ap.production/LLB.img2"; zip_ipsw norfile
make_ipsw badmagic; echo junk > "$T/badmagic.d/Firmware/dfu/iBSS.n45ap.RELEASE.dfu"; zip_ipsw badmagic
echo "not a zip" > "$T/garbage.ipsw"

expect "resolves legacy kernelcache key"      'Kernel +kernelcache.restore'    check --ipsw "$T/good.ipsw"
expect "resolves device tree from manifest"   'DeviceTree +.*DeviceTree.n45ap' check --ipsw "$T/good.ipsw"
expect "check rejects a wrong SHA-1"          'not Apple.s iPod1,1_1.1.4'      check --ipsw "$T/good.ipsw"
expect "restore refuses a wrong SHA-1"        'not Apple.s iPod1,1_1.1.4'      restore --yes --ipsw "$T/good.ipsw"
expect "reports a missing WTF"                'missing: WTF.s5l8900xall'       check --ipsw "$T/nowtf.ipsw"
expect "accepts an external WTF"              'DFU pass 1 +/.*WTF'             check --ipsw "$T/nowtf.ipsw" --wtf "$T/good.d/Firmware/dfu/WTF.s5l8900xall.RELEASE.dfu"
expect "reports a missing NOR image"          'missing: LLB.img2'              check --ipsw "$T/norfile.ipsw"
expect "rejects a corrupt DFU file"            'not an S5L8900 DFU image'       check --ipsw "$T/badmagic.ipsw"
expect "rejects a file that is not a zip"     'Could not extract'              check --ipsw "$T/garbage.ipsw"
expect "rejects a missing file"               'No such file'                   check --ipsw "$T/none.ipsw"
expect "rejects unknown options"              'usage:'                         restore --ipsw "$T/good.ipsw" --force
expect "requires --ipsw"                      'usage:'                         restore

echo "$pass passed, $bad failed"
[ $bad -eq 0 ]
