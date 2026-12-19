# private-pki-secure-certificate-management
Private two-tier PKI with HTTPS, mutual TLS and certificate revocation on three VMs, built for a fictional diagnostic company.
# Private PKI and Secure Certificate Management

A small lab project: a private two-tier PKI (Root CA and Issuing CA) with an HTTPS portal that requires client certificates (mutual TLS) and certificate revocation with a CRL. Built on three virtual machines for a fictional diagnostic company, Dhrubotara Diagnostics Ltd. Only synthetic data is used. This is a lab demo, not a production system.

## Lab setup

Three Xubuntu VMs in VirtualBox, on one NAT Network (`PKI-NAT`, `10.77.0.0/24`). User on all VMs: `labadmin`.

| VM | Hostname | IP | Role | Script |
|---|---|---|---|---|
| VM1 | pki-ca | 10.77.0.4 | Root CA, Issuing CA, public CA files | `01_ca_vm1.sh` |
| VM2 | pki-server | 10.77.0.3 | HTTPS portal with mTLS (Nginx, Gunicorn, Flask) | `02_server_vm2.sh` |
| VM3 | pki-client | 10.77.0.5 | Branch client and static website | `03_client_vm3.sh` |

Host names used by the scripts: `ca.dhrubotara.test` (10.77.0.4) and `portal.dhrubotara.test` (10.77.0.3).

Note: the IPs come from DHCP. If your VMs get different addresses, change the IPs in the `/etc/hosts` block at the top of each script (and `CA=` in scripts 2 and 3).

## Requirements

- 3 Xubuntu (or Ubuntu desktop) VMs, about 3 GB RAM each, with internet access for installing packages
- All three VMs on the same NAT Network, with the IPs above
- A user named `labadmin` with sudo rights

## How to run

Run the scripts in this order, each one on its own VM:

```bash
bash 01_ca_vm1.sh        # VM1
bash 02_server_vm2.sh    # VM2 (asks for the VM1 password once)
bash 03_client_vm3.sh    # VM3 (asks for the VM1 password once)
```

Each script deletes its old work and rebuilds everything, then prints test results.

## Tests

On VM3:

```bash
~/pki-client/test.sh
```

1. No certificate: rejected (HTTP 400)
2. Valid client certificate: accepted (HTTP 200, "Verified")
3. Upload a synthetic file: accepted (HTTP 302)

## Revocation demo

```bash
sudo /opt/pki/revoke.sh      # VM1: revoke the branch certificate
sudo update-crl              # VM2: load the new CRL
~/pki-client/test.sh         # VM3: tests 2 and 3 now fail (HTTP 400)
bash 03_client_vm3.sh        # VM3: issue a new certificate, access works again
```

## Browser demo (VM3, Firefox)

1. Import `http://ca.dhrubotara.test/root.crt` as a trusted authority.
2. Import `~/pki-client/branch-dhaka-01.p12` (password `lab123`) under Your Certificates.
3. Open `https://portal.dhrubotara.test/` and choose the certificate.
4. The static branch site is at `http://localhost/` on VM3.

## Notes

- CA keys have no passphrase and the root CA is online. This is a lab simplification.
- Private keys are never committed. Only the scripts are in this repository.
