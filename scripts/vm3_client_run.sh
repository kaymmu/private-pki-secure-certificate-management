#!/usr/bin/env bash
# RUN ON VM3 (pki-client, 10.77.0.5) AFTER vm1 and vm2.   Command:  bash vm3_client_run.sh
# You will be asked for the labadmin password of VM1 ONCE.
set -euo pipefail
if [ $EUID -ne 0 ]; then exec sudo bash "$0" "$@"; fi
export DEBIAN_FRONTEND=noninteractive
CA=10.77.0.4; CAU=labadmin
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ControlMaster=auto -o ControlPath=/tmp/pki-ssh-%r@%h -o ControlPersist=120"
W=/home/labadmin/pki-client
N=branch-dhaka-01

echo "=== [1/6] Packages + hosts ==="
apt-get update -y
apt-get install -y nginx openssl curl openssh-client
sed -i '/pki-ca\|pki-server\|pki-client\|dhrubotara.test/d' /etc/hosts
cat >> /etc/hosts <<H
10.77.0.4 pki-ca ca.dhrubotara.test
10.77.0.3 pki-server portal.dhrubotara.test
10.77.0.5 pki-client
H

echo "=== [2/6] Client key + CSR (key stays on this VM) ==="
rm -rf $W; mkdir -p $W; cd $W
openssl genrsa -out $N.key 3072
openssl req -new -key $N.key -subj "/C=BD/O=Dhrubotara Diagnostics Ltd (LAB)/CN=$N" -out $N.csr

echo "=== [3/6] Get CSR signed by Issuing CA on VM1 (enter VM1 password) ==="
scp $SSHO $N.csr $CAU@$CA:/tmp/cli-$N.csr
ssh $SSHO $CAU@$CA "sudo /opt/pki/sign.sh client /tmp/cli-$N.csr 90 /tmp/cli-$N.crt"
scp $SSHO $CAU@$CA:/tmp/cli-$N.crt $W/$N.crt
ssh $SSHO -O exit $CAU@$CA 2>/dev/null || true
curl -sf http://ca.dhrubotara.test/root.crt -o root.crt
curl -sf http://ca.dhrubotara.test/issuing.crt -o issuing.crt
curl -sf http://ca.dhrubotara.test/chain.pem -o chain.pem
cat $N.crt issuing.crt > $N-fullchain.crt
chmod 600 $N.key
echo "--- verify client cert chain (expect OK):"
openssl verify -CAfile root.crt -untrusted issuing.crt $N.crt
openssl x509 -in $N.crt -noout -subject -issuer -dates -ext extendedKeyUsage
# browser-importable bundle (password: lab123)
openssl pkcs12 -export -inkey $N.key -in $N.crt -certfile issuing.crt -name $N -out $N.p12 -passout pass:lab123

echo "=== [4/6] Test script ==="
cat > $W/test.sh <<'T'
#!/usr/bin/env bash
cd /home/labadmin/pki-client
echo "TEST 1: no client certificate (expect REJECTED, 400)"
curl -s -o /dev/null -w "HTTP status: %{http_code}\n" --cacert root.crt https://portal.dhrubotara.test/
echo
echo "TEST 2: with CA-signed client certificate (expect 200 + 'Verified')"
curl -s -w "\nHTTP status: %{http_code}\n" --cacert root.crt --cert branch-dhaka-01-fullchain.crt --key branch-dhaka-01.key https://portal.dhrubotara.test/ | grep -i "Verified\|HTTP status" | sed 's/<[^>]*>/ /g' | head -5
echo
echo "TEST 3: upload a synthetic document (expect 302 redirect / accepted)"
echo "Synthetic lab report $(date)" > branch-test.txt
curl -s -o /dev/null -w "HTTP status: %{http_code}\n" --cacert root.crt --cert branch-dhaka-01-fullchain.crt --key branch-dhaka-01.key -F "document=@branch-test.txt" https://portal.dhrubotara.test/upload
T
chmod +x $W/test.sh

echo "=== [5/6] Static client website ==="
rm -rf /var/www/branch; mkdir -p /var/www/branch
cat > /var/www/branch/index.html <<'H'
<!doctype html><html><head><meta charset="utf-8"><title>Dhrubotara Branch - Dhaka 01</title>
<style>body{font-family:system-ui;background:#f2f5fa;color:#17243a;margin:0}header{background:#102542;color:#fff;padding:22px 6%}
.w{max-width:900px;margin:30px auto;padding:0 20px}.c{background:#fff;border:1px solid #e0e7f0;border-radius:12px;padding:20px;margin:16px 0}
code{background:#eef2f8;padding:2px 6px;border-radius:4px}a{color:#1769aa}</style></head><body>
<header><h1>Dhrubotara Diagnostics Ltd</h1><div>Branch Client: Dhaka 01 (branch-dhaka-01)</div></header>
<div class="w">
<div class="c"><h2>Branch Terminal</h2><p>This branch machine holds a private key and a certificate issued by the <b>Dhrubotara Lab Issuing CA</b>. It uses them to authenticate to the head-office portal with mutual TLS.</p></div>
<div class="c"><h2>Links</h2><ul>
<li><a href="https://portal.dhrubotara.test/">Head-office secure portal</a> (needs the client certificate; browser will refuse without it)</li>
<li><a href="http://ca.dhrubotara.test/">Public CA files (Root CA, Issuing CA, CRLs)</a></li></ul></div>
<div class="c"><h2>Demo commands</h2>
<p>Run in a terminal on this VM: <code>~/pki-client/test.sh</code></p>
<ol><li>No certificate &rarr; rejected</li><li>Valid certificate &rarr; accepted</li><li>Upload document &rarr; stored on server</li><li>After revocation on CA &rarr; the same test is rejected</li></ol></div>
<p>PKI lab demonstration &bull; synthetic data only</p></div></body></html>
H
cat > /etc/nginx/sites-available/branch-site <<'N'
server { listen 80 default_server; server_name pki-client localhost 10.77.0.5; root /var/www/branch; index index.html; }
N
ln -sfn /etc/nginx/sites-available/branch-site /etc/nginx/sites-enabled/branch-site
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl restart nginx
chown -R labadmin:labadmin $W

echo "=== [6/6] Running tests ==="
sudo -u labadmin bash $W/test.sh
echo
echo "--- Static site check:"
curl -s http://localhost/ | grep -o "<title>.*</title>"
echo
echo "############ VM3 DONE ############"
echo "Static site:   http://localhost/   (open in browser on this VM)"
echo "Re-run tests:  ~/pki-client/test.sh"
echo "Browser cert (optional): ~/pki-client/$N.p12  password: lab123"
echo
echo "REVOCATION DEMO:"
echo " 1) VM1:  sudo /opt/pki/revoke.sh"
echo " 2) VM2:  sudo update-crl"
echo " 3) VM3:  ~/pki-client/test.sh   -> TEST 2 and 3 now fail"
