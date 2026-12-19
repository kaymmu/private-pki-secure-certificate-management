#!/usr/bin/env bash
# RUN ON VM1 (pki-ca, 10.77.0.4) FIRST.   Command:  bash vm1_ca_run.sh
# Wipes old /opt/pki and rebuilds Root CA + Issuing CA (lab: keys have NO passphrase so everything is automatic)
set -euo pipefail
if [ $EUID -ne 0 ]; then exec sudo bash "$0" "$@"; fi
export DEBIAN_FRONTEND=noninteractive

echo "=== [1/7] Packages + hosts ==="
apt-get update -y
apt-get install -y openssl nginx openssh-server curl
sed -i '/pki-ca\|pki-server\|pki-client\|dhrubotara.test/d' /etc/hosts
cat >> /etc/hosts <<H
10.77.0.4 pki-ca ca.dhrubotara.test
10.77.0.3 pki-server portal.dhrubotara.test
10.77.0.5 pki-client
H
systemctl enable --now ssh

echo "=== [2/7] Wipe old CA ==="
rm -rf /opt/pki /var/www/pki
ROOT=/opt/pki/root; ISS=/opt/pki/issuing; PUB=/var/www/pki
mkdir -p $ROOT/{private,certs,newcerts,crl} $ISS/{private,csr,certs,newcerts,crl} $PUB
touch $ROOT/index.txt $ISS/index.txt
echo 1000 > $ROOT/serial; echo 1000 > $ROOT/crlnumber
echo 2000 > $ISS/serial;  echo 2000 > $ISS/crlnumber

echo "=== [3/7] OpenSSL configs ==="
cat > $ROOT/root.cnf <<'C'
[ ca ]
default_ca = CA_default
[ CA_default ]
dir               = /opt/pki/root
database          = $dir/index.txt
serial            = $dir/serial
crlnumber         = $dir/crlnumber
new_certs_dir     = $dir/newcerts
private_key       = $dir/private/root.key
certificate       = $dir/certs/root.crt
default_md        = sha256
default_days      = 1825
default_crl_days  = 365
policy            = policy_any
unique_subject    = no
copy_extensions   = none
[ policy_any ]
countryName       = supplied
organizationName  = supplied
commonName        = supplied
[ req ]
prompt             = no
distinguished_name = dn_root
x509_extensions    = v3_root
[ dn_root ]
C  = BD
O  = Dhrubotara Diagnostics Ltd (LAB)
CN = Dhrubotara Lab Root CA
[ v3_root ]
basicConstraints     = critical, CA:TRUE, pathlen:1
keyUsage             = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[ v3_issuing ]
basicConstraints       = critical, CA:TRUE, pathlen:0
keyUsage               = critical, keyCertSign, cRLSign
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid:always
crlDistributionPoints  = URI:http://ca.dhrubotara.test/root.crl.pem
C
cat > $ISS/issuing.cnf <<'C'
[ ca ]
default_ca = CA_default
[ CA_default ]
dir               = /opt/pki/issuing
database          = $dir/index.txt
serial            = $dir/serial
crlnumber         = $dir/crlnumber
new_certs_dir     = $dir/newcerts
private_key       = $dir/private/issuing.key
certificate       = $dir/certs/issuing.crt
default_md        = sha256
default_days      = 90
default_crl_days  = 30
policy            = policy_any
unique_subject    = no
copy_extensions   = none
[ policy_any ]
countryName       = supplied
organizationName  = supplied
commonName        = supplied
[ server_cert ]
basicConstraints       = critical, CA:FALSE
keyUsage               = critical, digitalSignature, keyEncipherment
extendedKeyUsage       = serverAuth
subjectAltName         = DNS:portal.dhrubotara.test
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid:always
crlDistributionPoints  = URI:http://ca.dhrubotara.test/issuing.crl.pem
[ client_cert ]
basicConstraints       = critical, CA:FALSE
keyUsage               = critical, digitalSignature
extendedKeyUsage       = clientAuth
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid:always
crlDistributionPoints  = URI:http://ca.dhrubotara.test/issuing.crl.pem
C

echo "=== [4/7] Create Root CA, Issuing CA ==="
openssl genrsa -out $ROOT/private/root.key 4096
openssl req -config $ROOT/root.cnf -key $ROOT/private/root.key -new -x509 -days 3650 -sha256 -out $ROOT/certs/root.crt
openssl genrsa -out $ISS/private/issuing.key 3072
openssl req -new -key $ISS/private/issuing.key -subj "/C=BD/O=Dhrubotara Diagnostics Ltd (LAB)/CN=Dhrubotara Lab Issuing CA" -out $ISS/csr/issuing.csr
openssl ca -batch -config $ROOT/root.cnf -extensions v3_issuing -days 1825 -notext -in $ISS/csr/issuing.csr -out $ISS/certs/issuing.crt
chmod 600 $ROOT/private/root.key $ISS/private/issuing.key
openssl ca -config $ROOT/root.cnf -gencrl -out $ROOT/crl/root.crl.pem
openssl ca -config $ISS/issuing.cnf -gencrl -out $ISS/crl/issuing.crl.pem

echo "=== [5/7] Helper scripts (sign / revoke) ==="
cat > /opt/pki/sign.sh <<'S'
#!/usr/bin/env bash
# usage: sign.sh <server|client> <csr> <days> <out.crt>
set -euo pipefail
P=$1; CSR=$2; DAYS=$3; OUT=$4
[[ "$P" == server || "$P" == client ]] || { echo "bad profile"; exit 1; }
openssl ca -batch -config /opt/pki/issuing/issuing.cnf -extensions ${P}_cert -days "$DAYS" -notext -md sha256 -in "$CSR" -out "$OUT"
chmod 644 "$OUT"
echo "SIGNED: $OUT"
S
cat > /opt/pki/revoke.sh <<'S'
#!/usr/bin/env bash
# usage: sudo /opt/pki/revoke.sh [CN]   (default branch-dhaka-01)
set -euo pipefail
CN=${1:-branch-dhaka-01}
ISS=/opt/pki/issuing
SERIAL=$(awk -F'\t' -v cn="/CN=$CN" '$1=="V" && index($6,cn){s=$4} END{print s}' $ISS/index.txt)
[ -n "$SERIAL" ] || { echo "No valid cert found for $CN"; exit 1; }
echo "Revoking $CN (serial $SERIAL)"
openssl ca -config $ISS/issuing.cnf -revoke $ISS/newcerts/$SERIAL.pem -crl_reason keyCompromise
openssl ca -config $ISS/issuing.cnf -gencrl -out $ISS/crl/issuing.crl.pem
cp $ISS/crl/issuing.crl.pem /var/www/pki/issuing.crl.pem
chmod 644 /var/www/pki/issuing.crl.pem
echo "Revoked. New CRL published at http://ca.dhrubotara.test/issuing.crl.pem"
openssl crl -in /var/www/pki/issuing.crl.pem -noout -text | grep -A3 "Revoked Certificates" || true
S
chmod 755 /opt/pki/sign.sh /opt/pki/revoke.sh
echo "labadmin ALL=(root) NOPASSWD: /opt/pki/sign.sh" > /etc/sudoers.d/pki-sign
chmod 440 /etc/sudoers.d/pki-sign
visudo -cf /etc/sudoers.d/pki-sign

echo "=== [6/7] Publish public files with Nginx ==="
install -m 644 $ROOT/certs/root.crt $PUB/root.crt
install -m 644 $ISS/certs/issuing.crt $PUB/issuing.crt
install -m 644 $ROOT/crl/root.crl.pem $PUB/root.crl.pem
install -m 644 $ISS/crl/issuing.crl.pem $PUB/issuing.crl.pem
cat $ISS/certs/issuing.crt $ROOT/certs/root.crt > $PUB/chain.pem
chmod 644 $PUB/chain.pem
cat > /etc/nginx/sites-available/pki-ca <<'N'
server {
    listen 80 default_server;
    server_name ca.dhrubotara.test 10.77.0.4;
    root /var/www/pki;
    autoindex on;
    default_type application/octet-stream;
}
N
ln -sfn /etc/nginx/sites-available/pki-ca /etc/nginx/sites-enabled/pki-ca
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl restart nginx

echo "=== [7/7] Checks ==="
openssl verify -CAfile $ROOT/certs/root.crt $ISS/certs/issuing.crt
openssl x509 -in $ROOT/certs/root.crt -noout -subject -dates
openssl x509 -in $ISS/certs/issuing.crt -noout -subject -issuer -dates
curl -s http://localhost/ | head -20
echo
echo "############ VM1 DONE ############"
echo "Now run vm2_server_run.sh on VM2, then vm3_client_run.sh on VM3."
echo "Later (revocation demo), on THIS VM run:  sudo /opt/pki/revoke.sh"
