#!/usr/bin/env bash
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "$RUNNER_OS" == Linux && "$GITHUB_REF" == refs/heads/lab/erovoice-webview-vpn ]]
umask 077
tmp="$RUNNER_TEMP/webview-lab"
mkdir "$tmp"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$PATH"
command -v sdkmanager avdmanager adb
echo "$ANDROID_HOME/platform-tools" >> "$GITHUB_PATH"
test -c /dev/kvm
sudo chown "$(id -u)" /dev/kvm
if ! command -v wg >/dev/null || ! command -v tcpdump >/dev/null; then
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends wireguard-tools tcpdump
fi
if ! sudo ip link add dev wg-lab type wireguard; then
    sudo apt-get install -y --no-install-recommends wireguard-go
    sudo wireguard-go wg-lab
fi
sudo ip address add 10.88.0.1/24 dev wg-lab
sudo ip -6 address add 2001:db8:88::1/64 dev wg-lab nodad
for ip in 192.0.2.1 192.0.2.2 192.0.2.53 192.0.2.54; do
    sudo ip address add "$ip/32" dev lo
done
for ip in 2001:db8:99::1 2001:db8:99::2; do
    sudo ip -6 address add "$ip/128" dev lo nodad
done
wg genkey > "$tmp/server.key"
sudo wg set wg-lab private-key "$tmp/server.key" listen-port 51820
for n in 2 3; do
    wg genkey > "$tmp/client$n.key"
    sudo wg set wg-lab peer "$(wg pubkey < "$tmp/client$n.key")" allowed-ips "10.88.0.$n/32,2001:db8:88::$n/128"
    cat > "$tmp/$n.conf" <<EOF
[Interface]
PrivateKey = $(cat "$tmp/client$n.key")
Address = 10.88.0.$n/32, 2001:db8:88::$n/128
DNS = 192.0.2.54
[Peer]
PublicKey = $(wg pubkey < "$tmp/server.key")
Endpoint = 10.0.2.2:51820
AllowedIPs = 0.0.0.0/0, ::/0
EOF
done
sudo ip link set wg-lab up
mkdir -p src/main/res/raw build/lab-src
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=LabCA \
    -keyout "$tmp/ca.key" -out src/main/res/raw/lab_ca.pem 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -subj /CN=lab.test \
    -keyout "$tmp/tls.key" -out "$tmp/tls.csr" 2>/dev/null
openssl x509 -req -in "$tmp/tls.csr" -CA src/main/res/raw/lab_ca.pem \
    -CAkey "$tmp/ca.key" -set_serial 10 -days 1 -out "$tmp/tls.pem" \
    -extfile <(echo 'subjectAltName=DNS:*.lab.test,IP:192.0.2.1,IP:192.0.2.2,IP:2001:db8:99::1,IP:2001:db8:99::2')

# Only replace the trace endpoint in the build copy. Keep all VPN checks.
native=../../android/app/src/main/java/com/meteor/kikoeruflutter
cp "$native"/{VpnStore,VpnProfile,IraukanVpnService}.java build/lab-src/
grep -q 'https://www.cloudflare.com/cdn-cgi/trace' "$native/VpnRuntime.java"
sed 's#https://www.cloudflare.com/cdn-cgi/trace#https://192.0.2.1:8445/trace#' \
    "$native/VpnRuntime.java" > build/lab-src/VpnRuntime.java

image='system-images;android-36;google_apis;x86_64'
sdkmanager 'platforms;android-35' 'build-tools;35.0.0' emulator "$image" > "$tmp/sdk.log" ||
    { tail -c 900 "$tmp/sdk.log"; exit 1; }
command -v emulator
export ANDROID_AVD_HOME="$tmp/avd"
mkdir "$ANDROID_AVD_HOME"
echo no | avdmanager create avd -n lab -k "$image" --device pixel_6
emulator -list-avds | grep -Fx lab
# The DNS fixture receives only the capability to bind port 53, never root.
sudo setpriv --reuid="$(id -u)" --regid="$(id -g)" --init-groups \
    --inh-caps=+net_bind_service --ambient-caps=+net_bind_service \
    /usr/bin/python3 -I -u dns.py "$tmp/dns.pid" > "$tmp/dns.log" &
dns=$!
timeout 10 bash -c 'until grep -qx READY "$1"; do sleep 0.1; done' _ "$tmp/dns.log"
emulator -avd lab -no-window -no-boot-anim -no-snapshot -no-audio \
    -dns-server 192.0.2.53 -tcpdump "$tmp/underlay.pcap" \
    -gpu swiftshader -accel on -cores 2 > "$tmp/emulator.log" 2>&1 &
emu=$!
trap 'tail -20 "$tmp/emulator.log"' ERR
curl --fail --silent --show-error -L https://services.gradle.org/distributions/gradle-8.14.3-bin.zip -o "$tmp/g.zip"
echo "bd71102213493060956ec229d946beee57158dbd89d0e62b91bca0fa2c5f3531  $tmp/g.zip" | sha256sum -c -
unzip -q "$tmp/g.zip" -d "$tmp"
"$tmp/gradle-8.14.3/bin/gradle" --no-daemon --console=plain assembleDebug
kill -0 "$emu" "$dns"
timeout 180 adb wait-for-device
timeout 180 bash -c 'until [[ $(adb shell getprop sys.boot_completed | tr -d "\r") == 1 ]]; do sleep 2; done'
adb shell input keyevent 82
# The emulator's -tcpdump monitors the virtual modem, not the separate Wi-Fi simulator.
adb shell svc wifi disable
adb shell svc data enable
# Only complete frames already on disk here can predate the APK by construction.
stat -c %s "$tmp/underlay.pcap" > "$tmp/before-install"
adb install -t build/outputs/apk/debug/*-debug.apk
adb shell appops set com.noirero.lab.webview ACTIVATE_VPN allow
adb shell wm dismiss-keyguard
timeout 90 adb shell am wait-for-broadcast-barrier
