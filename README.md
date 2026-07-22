# Alpine Aliyun Autodeploy

Fully unattended Alpine 3.23 installation for an Aliyun ECS rescue environment.

WARNING: This script permanently erases `/dev/vda` without an interactive confirmation. Run it only from the Alpine 3.23 virt ISO rescue system when `/dev/vda` is the intended system disk.

The script automatically:

- finds the current Aliyun Alpine mirror URL;
- installs Alpine in `sys` mode to `/dev/vda`;
- generates and applies a random 12-character root password containing unambiguous uppercase letters, lowercase letters, and digits;
- reboots before any configuration of the installed system;
- verifies the new boot and root disk after reboot;
- persists DNS `1.1.1.1` and `8.8.8.8` with a blank domain;
- configures Aliyun `v3.23/main` and `v3.23/community` repositories;
- installs `curl` and `vim` and enables SSH root password login.

Run from the Alpine rescue shell:

```sh
setup-interfaces -ar && wget -qO alpine-aliyun-autodeploy.sh https://raw.githubusercontent.com/ylcfq/alpine-aliyun-autodeploy/main/alpine-aliyun-autodeploy.sh && chmod 700 alpine-aliyun-autodeploy.sh && ./alpine-aliyun-autodeploy.sh
```

The rescue session disconnects during the mandatory reboot. The full password is printed on its own `ROOT PASSWORD:` console line after reboot and is also stored in a root-only file. After logging in, read it with:

```sh
cat /var/lib/aliyun-alpine-deploy/root-password
```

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
