set -eu
cd /sys/kernel/config/usb_gadget
g=pikvm-hid
udc=fe980000.usb

# Configfs supplies the attribute files. Remove only our own links and
# directories, in dependency order, including after a partial start.
cleanup() {
    [[ -d $g ]] || return 0
    if [[ -n $(cat "$g/UDC") ]]; then
        echo "" > "$g/UDC"
    fi
    rm -f "$g/configs/c.1/"hid.{keyboard,mouse}
    for dir in configs/c.1/strings/0x409 configs/c.1 functions/hid.{keyboard,mouse} strings/0x409; do
        if [[ -d $g/$dir ]]; then rmdir "$g/$dir"; fi
    done
    rmdir "$g"
}

cleanup
[[ $1 == start ]] || exit 0
for attempt in {1..50}; do
    [[ -e /sys/class/udc/$udc ]] && break
    sleep 0.2
done
[[ -e /sys/class/udc/$udc ]] || { echo "Missing UDC $udc" >&2; exit 1; }

mkdir "$g"
cd "$g"
echo 0x1d6b > idVendor
echo 0x0104 > idProduct
mkdir strings/0x409 configs/c.1
echo PiKVM > strings/0x409/manufacturer
echo 'KVM keyboard and mouse' > strings/0x409/product
echo 0xC0 > configs/c.1/bmAttributes
echo 2 > configs/c.1/MaxPower

# Bind in keyboard, mouse order. Both use boot protocol for BIOS/KVMs.
hid() {
    local f=functions/hid.$1
    mkdir "$f"
    echo 1 > "$f/subclass"
    echo "$2" > "$f/protocol"
    echo "$3" > "$f/report_length"
    printf '%b' "$4" > "$f/report_desc"
    ln -s "$PWD/$f" configs/c.1/
}

# Modifiers, reserved byte, six keycodes and five LED output bits.
hid keyboard 1 8 '\x05\x01\x09\x06\xa1\x01\x05\x07\x19\xe0\x29\xe7\x15\x00\x25\x01\x75\x01\x95\x08\x81\x02\x95\x01\x75\x08\x81\x01\x95\x05\x75\x01\x05\x08\x19\x01\x29\x05\x91\x02\x95\x01\x75\x03\x91\x01\x95\x06\x75\x08\x15\x00\x25\x65\x05\x07\x19\x00\x29\x65\x81\x00\xc0'
# Three buttons and signed relative X/Y.
hid mouse 2 3 '\x05\x01\x09\x02\xa1\x01\x09\x01\xa1\x00\x05\x09\x19\x01\x29\x03\x15\x00\x25\x01\x95\x03\x75\x01\x81\x02\x95\x01\x75\x05\x81\x01\x05\x01\x09\x30\x09\x31\x15\x81\x25\x7f\x75\x08\x95\x02\x81\x06\xc0\xc0'
echo "$udc" > UDC
