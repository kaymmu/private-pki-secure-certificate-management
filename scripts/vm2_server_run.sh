#!/usr/bin/env bash
# RUN ON VM2 (pki-server, 10.77.0.3) AFTER vm1.   Command:  bash vm2_server_run.sh
# You will be asked for the labadmin password of VM1 ONCE (to get the certificate signed).
set -euo pipefail
if [ $EUID -ne 0 ]; then exec sudo bash "$0" "$@"; fi
export DEBIAN_FRONTEND=noninteractive
CA=10.77.0.4; CAU=labadmin
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ControlMaster=auto -o ControlPath=/tmp/pki-ssh-%r@%h -o ControlPersist=120"

echo "=== [1/8] Packages + hosts ==="
apt-get update -y
apt-get install -y nginx python3 python3-venv python3-pip openssl curl openssh-client cron
sed -i '/pki-ca\|pki-server\|pki-client\|dhrubotara.test/d' /etc/hosts
cat >> /etc/hosts <<H
10.77.0.4 pki-ca ca.dhrubotara.test
10.77.0.3 pki-server portal.dhrubotara.test
10.77.0.5 pki-client
H

echo "=== [2/8] Wipe old server setup ==="
systemctl stop pki-portal 2>/dev/null || true
systemctl stop nginx 2>/dev/null || true
rm -rf /opt/pki-server /etc/nginx/sites-enabled/pki-portal
B=/opt/pki-server
mkdir -p $B/{app,certs,uploads,logs}

echo "=== [3/8] Python app ==="
python3 -m venv $B/venv
$B/venv/bin/pip install --upgrade pip
$B/venv/bin/pip install Flask gunicorn
cat > $B/app/app.py <<'PY'
from flask import Flask, request, render_template_string, redirect, url_for, flash
from pathlib import Path
from datetime import datetime, timezone
from werkzeug.utils import secure_filename
import os, json
app = Flask(__name__)
app.secret_key = os.environ.get("PKI_PORTAL_SECRET", "lab-demo-change-this")
UPLOAD_DIR = Path("/opt/pki-server/uploads")
LOG_FILE = Path("/opt/pki-server/logs/events.jsonl")
UPLOAD_DIR.mkdir(parents=True, exist_ok=True)
LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
PAGE = '''<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Dhrubotara Secure Portal</title><style>*{box-sizing:border-box}body{margin:0;background:#f2f5fa;color:#17243a;font:15px system-ui}header{background:#102542;color:white;padding:22px 5%;display:flex;justify-content:space-between}.wrap{max-width:1000px;margin:30px auto;padding:0 20px}h1{font-size:26px}.sub,.muted{color:#687991}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:16px}.card{background:white;border:1px solid #e0e7f0;border-radius:13px;padding:20px;margin-top:16px}.k{font-size:12px;text-transform:uppercase;letter-spacing:.08em;color:#738198}.v{font-size:21px;font-weight:700;margin:8px 0}.good{color:#087c59}.bad{color:#bd3b45}button{background:#1769aa;color:white;border:0;border-radius:8px;padding:11px 17px;font-weight:650}table{width:100%;border-collapse:collapse}td,th{text-align:left;padding:10px 8px;border-bottom:1px solid #edf0f5;overflow-wrap:anywhere}.flash{background:#e8f7f0;padding:12px;border-radius:8px}</style></head><body><header><b>DHRUBOTARA<br><small>PKI-secured branch services</small></b><b>HEAD OFFICE PORTAL</b></header><div class="wrap"><h1>Secure Branch Document Portal</h1><p class="sub">Certificate-authenticated file submission and audit overview.</p>{% for m in get_flashed_messages() %}<p class="flash">{{m}}</p>{% endfor %}<div class="grid"><div class="card"><div class="k">Transport security</div><div class="v good">HTTPS + mTLS</div><p class="muted">Client certificate required by Nginx.</p></div><div class="card"><div class="k">Client certificate</div><div class="v {{'good' if verified else 'bad'}}">{{'Verified' if verified else 'Not verified'}}</div><p class="muted">{{subject or 'No verified client identity'}}</p></div><div class="card"><div class="k">Accepted uploads</div><div class="v">{{files|length}}</div></div></div><div class="card"><h2>Submit a document</h2><p class="muted">Only a valid client certificate can upload.</p><form action="/upload" method="post" enctype="multipart/form-data"><input type="file" name="document" required><p><button>Upload securely</button></p></form></div><div class="card"><h2>Recent uploaded documents</h2><table><tr><th>Filename</th><th>Size</th><th>Modified UTC</th></tr>{% for f in files %}<tr><td>{{f.name}}</td><td>{{f.size}} bytes</td><td>{{f.modified}}</td></tr>{% else %}<tr><td colspan="3">No documents uploaded yet.</td></tr>{% endfor %}</table></div><p class="muted">PKI lab demonstration • Branch identity validated at TLS layer.</p></div></body></html>'''
def verified(): return request.headers.get("X-SSL-Client-Verify", "") == "SUCCESS"
def record(event, **fields):
    with LOG_FILE.open("a", encoding="utf-8") as f: f.write(json.dumps({"time":datetime.now(timezone.utc).isoformat(),"event":event,**fields})+"\n")
@app.get("/")
def index():
    ok=verified(); subject=request.headers.get("X-SSL-Client-S-DN", "") if ok else ""
    files=[]
    for p in sorted(UPLOAD_DIR.iterdir(),key=lambda x:x.stat().st_mtime,reverse=True):
        if p.is_file(): files.append({"name":p.name,"size":p.stat().st_size,"modified":datetime.fromtimestamp(p.stat().st_mtime,timezone.utc).strftime("%Y-%m-%d %H:%M:%S")})
    return render_template_string(PAGE,verified=ok,subject=subject,files=files)
@app.post("/upload")
def upload():
    if not verified(): record("upload_rejected",reason="client_certificate_not_verified"); return "Client certificate verification required",403
    f=request.files.get("document")
    if not f or not f.filename: flash("Choose a file first."); return redirect(url_for("index"))
    name=secure_filename(f.filename)
    if not name: return "Invalid filename",400
    target=UPLOAD_DIR/name
    if target.exists(): target=UPLOAD_DIR/(target.stem+"_"+datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")+target.suffix)
    f.save(target); record("upload_accepted",filename=target.name,client_subject=request.headers.get("X-SSL-Client-S-DN","unknown")); flash("Upload accepted: "+target.name)
    return redirect(url_for("index"))
@app.get("/health")
def health(): return {"status":"ok","service":"pki-portal"}
PY
cat > /etc/systemd/system/pki-portal.service <<'U'
[Unit]
Description=Dhrubotara PKI Flask Portal
After=network.target
[Service]
User=www-data
Group=www-data
WorkingDirectory=/opt/pki-server/app
Environment=PYTHONUNBUFFERED=1
ExecStart=/opt/pki-server/venv/bin/gunicorn --workers 2 --bind 127.0.0.1:8000 app:app
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
U

echo "=== [4/8] Server key + CSR (key stays on this VM) ==="
openssl genrsa -out $B/certs/server.key 3072
chmod 600 $B/certs/server.key
openssl req -new -key $B/certs/server.key -subj "/C=BD/O=Dhrubotara Diagnostics Ltd (LAB)/CN=portal.dhrubotara.test" -out $B/certs/server.csr

echo "=== [5/8] Get CSR signed by the Issuing CA on VM1 (enter VM1 password) ==="
scp $SSHO $B/certs/server.csr $CAU@$CA:/tmp/srv-portal.csr
ssh $SSHO $CAU@$CA "sudo /opt/pki/sign.sh server /tmp/srv-portal.csr 365 /tmp/srv-portal.crt"
scp $SSHO $CAU@$CA:/tmp/srv-portal.crt /tmp/srv-portal.crt
ssh $SSHO -O exit $CAU@$CA 2>/dev/null || true
curl -sf http://ca.dhrubotara.test/issuing.crt -o /tmp/issuing.crt
curl -sf http://ca.dhrubotara.test/chain.pem -o $B/certs/ca-chain.pem
cat /tmp/srv-portal.crt /tmp/issuing.crt > $B/certs/server.crt
openssl verify -CAfile $B/certs/ca-chain.pem -untrusted /tmp/issuing.crt /tmp/srv-portal.crt

echo "=== [6/8] CRL update tool (revocation) ==="
cat > /usr/local/bin/update-crl <<'S'
#!/usr/bin/env bash
# Downloads root+issuing CRLs from the CA, verifies signatures, reloads nginx if changed
set -e
D=/opt/pki-server/certs; T=$(mktemp -d)
curl -sf http://ca.dhrubotara.test/root.crl.pem    -o $T/root.crl.pem
curl -sf http://ca.dhrubotara.test/issuing.crl.pem -o $T/issuing.crl.pem
openssl crl -in $T/root.crl.pem    -CAfile $D/ca-chain.pem -noout
openssl crl -in $T/issuing.crl.pem -CAfile $D/ca-chain.pem -noout
cat $T/issuing.crl.pem $T/root.crl.pem > $T/crl.pem
if ! cmp -s $T/crl.pem $D/crl.pem; then
  cp $T/crl.pem $D/crl.pem; chmod 644 $D/crl.pem
  nginx -t && systemctl reload nginx
  echo "CRL updated and nginx reloaded"
else
  echo "CRL unchanged"
fi
rm -rf $T
S
chmod 755 /usr/local/bin/update-crl
# first CRL install (nginx not yet running with ssl_crl)
curl -sf http://ca.dhrubotara.test/root.crl.pem -o /tmp/r.crl
curl -sf http://ca.dhrubotara.test/issuing.crl.pem -o /tmp/i.crl
cat /tmp/i.crl /tmp/r.crl > $B/certs/crl.pem
echo "* * * * * root /usr/local/bin/update-crl >> /var/log/update-crl.log 2>&1" > /etc/cron.d/update-crl

echo "=== [7/8] Nginx (HTTPS + mTLS + CRL) ==="
cat > /etc/nginx/sites-available/pki-portal <<'N'
server { listen 80; server_name portal.dhrubotara.test; return 301 https://$host$request_uri; }
server {
 listen 443 ssl; server_name portal.dhrubotara.test;
 ssl_certificate /opt/pki-server/certs/server.crt;
 ssl_certificate_key /opt/pki-server/certs/server.key;
 ssl_client_certificate /opt/pki-server/certs/ca-chain.pem;
 ssl_crl /opt/pki-server/certs/crl.pem;
 ssl_verify_client on; ssl_verify_depth 2;
 client_max_body_size 20M;
 location / {
  proxy_pass http://127.0.0.1:8000;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $remote_addr;
  proxy_set_header X-SSL-Client-Verify $ssl_client_verify;
  proxy_set_header X-SSL-Client-S-DN $ssl_client_s_dn;
  proxy_set_header X-SSL-Client-Issuer-DN $ssl_client_i_dn;
 }
}
N
ln -sfn /etc/nginx/sites-available/pki-portal /etc/nginx/sites-enabled/pki-portal
rm -f /etc/nginx/sites-enabled/default
chmod 644 $B/certs/server.crt $B/certs/ca-chain.pem $B/certs/crl.pem
chmod 755 $B $B/app $B/venv $B/venv/bin
chmod 644 $B/app/app.py
chown -R www-data:www-data $B/uploads $B/logs
chmod 750 $B/uploads $B/logs
nginx -t
systemctl daemon-reload
systemctl enable pki-portal nginx cron
systemctl restart pki-portal
systemctl restart nginx
sleep 3

echo "=== [8/8] Tests ==="
echo "--- app health (expect status ok):"
curl -s http://127.0.0.1:8000/health; echo
echo "--- service status:"
systemctl is-active pki-portal nginx
echo "--- HTTPS WITHOUT client cert (expect 400 No required SSL certificate):"
curl -s --cacert /opt/pki-server/certs/ca-chain.pem https://portal.dhrubotara.test/ | grep -i "400\|certificate" | head -3
echo
echo "############ VM2 DONE ############"
echo "Now run vm3_client_run.sh on VM3."
echo "Revocation demo later: after revoking on VM1, run on THIS VM:  sudo update-crl"
echo "Check uploads:  sudo ls -l /opt/pki-server/uploads ; sudo tail /opt/pki-server/logs/events.jsonl"
