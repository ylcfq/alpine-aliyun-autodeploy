# Alpine Aliyun Autodeploy

Automated Alpine 3.23 installation for an Aliyun ECS rescue environment. The only required input is the root password, entered twice with hidden input.

WARNING: This script permanently erases `/dev/vda` without an interactive confirmation. Run it only from the Alpine 3.23 virt ISO rescue system when `/dev/vda` is the intended system disk.

The script automatically:

- finds the current Aliyun Alpine mirror URL;
- installs Alpine in `sys` mode to `/dev/vda`;
- prompts for the root password twice with hidden input, then applies it without printing or storing it in plaintext;
- reboots before any configuration of the installed system;
- verifies the new boot and root disk after reboot;
- persists DNS `1.1.1.1` and `8.8.8.8` with a blank domain;
- configures Aliyun `v3.23/main` and `v3.23/community` repositories;
- installs `curl` and `vim` and enables SSH root password login.

Run from the Alpine rescue shell:

```sh
setup-interfaces -ar && wget -qO alpine-aliyun-autodeploy.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/alpine-aliyun-autodeploy.sh && chmod 700 alpine-aliyun-autodeploy.sh && ./alpine-aliyun-autodeploy.sh
```

Before `/dev/vda` is erased, the script asks you to enter and confirm the root password. The input is hidden, and the password is never printed or saved by the script, so keep it in a password manager. The rescue session disconnects during the mandatory reboot.

Completion checks:

```sh
cat /var/lib/aliyun-alpine-deploy/status
cat /var/lib/aliyun-alpine-deploy/complete
cat /var/log/aliyun-alpine-postboot.log
```

For a complete read-only verification after the first login, run:

```sh
wget -qO alpine-aliyun-verify.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/alpine-aliyun-verify.sh && chmod 700 alpine-aliyun-verify.sh && ./alpine-aliyun-verify.sh
```

The verifier checks the installed disk, Alpine release, reboot/post-boot state, DNS and DHCP persistence, Aliyun repositories, installed packages, SSH/root login, port 22, routing, DNS resolution, NTP, and root filesystem usage. It is read-only. The final `Failed: 0` result means all required checks passed; warnings are informational.

Before changing TCP tuning, check BBR/FQ support and the current state with:

```sh
wget -qO alpine-bbr-fq-check.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/alpine-bbr-fq-check.sh && chmod 700 alpine-bbr-fq-check.sh && ./alpine-bbr-fq-check.sh
```

This check is also read-only. It reports kernel BBR support, the matching `tcp_bbr` module file, the active congestion control, the default and active qdisc, and whether persistent BBR/FQ sysctl settings exist.

After confirming that the BBR module exists, enable BBR/FQ with:

```sh
wget -qO alpine-bbr-fq-enable.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/alpine-bbr-fq-enable.sh && chmod 700 alpine-bbr-fq-enable.sh && ./alpine-bbr-fq-enable.sh
```

This installs `iproute2` if `tc` is missing, loads `tcp_bbr`, writes `/etc/sysctl.d/99-bbr-fq.conf`, persists the module in `/etc/modules`, and applies `fq` to current non-loopback interfaces. It does not reboot automatically. Keep the VNC/console session available while applying the qdisc, then run the read-only check again.

For the VLESS REALITY configuration used by the previous node, the script checks for Xray at `/usr/local/bin/xray` and installs the latest official Xray release with a SHA-256 verification when it is missing. It then generates fresh credentials on the server, detects the current public IPv4 address, backs up any existing stopped configuration, and creates an OpenRC service. Run it once on a new server:

```sh
wget -qO xray-vless-reality-apple.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/xray-vless-reality-apple.sh && chmod 700 xray-vless-reality-apple.sh && ./xray-vless-reality-apple.sh
```

The default REALITY target and SNI are `www.apple.com`; they can be overridden without editing the script, for example with `TARGET=example.com:443 SNI=example.com ./xray-vless-reality-apple.sh`. The client URI and generated credentials are saved only in `/root/xray-client.txt` with mode `600`; do not paste that file or a screenshot of it into public chats. Open only TCP `22` and `443` in the ECS security group. Do not run the script a second time unless you intentionally want new credentials; it refuses to overwrite a running Xray service and backs up a stopped configuration before replacing it.

To diagnose why this Windows machine behaves differently when the local proxy is enabled, use the read-only PowerShell diagnostic:

```powershell
Invoke-WebRequest -UseBasicParsing -Uri https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/diagnose-windows-proxy-path.ps1 -OutFile .\diagnose-windows-proxy-path.ps1
powershell -ExecutionPolicy Bypass -File .\diagnose-windows-proxy-path.ps1 -Label off -OutputPath .\ssh-off.txt
```

Run the second command once with the proxy disabled (`-Label off`) and once with it enabled (`-Label on -OutputPath .\ssh-on.txt`). The diagnostic does not change proxy settings; it records Windows proxy modes, common proxy processes/listeners, routes, and raw TCP/SSH banner results.
