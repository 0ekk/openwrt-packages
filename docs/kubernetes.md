# Kubernetes node tools (kubelet, kubeadm, kubectl, crictl)

Kubernetes on OpenWrt x86_64, managed with `kubeadm`. The official binaries of the release are not used:
`kubelet` needs glibc there, here all programs are static. The source, the build script and the Go version are those
of the release. `crictl` is built from the cri-tools release of the same minor version. Design notes: [plans/2026-12-14-kubernetes.md](plans/2026-12-14-kubernetes.md).

## Install

Always name the minor version. `~` keeps it in `/etc/apk/world`, so `apk upgrade` installs patch releases
only:

```sh
V=1.37     # the minor version of your cluster
apk add "kubelet~$V" "kubeadm~$V" "kubectl~$V" "crictl~$V"
```

The packages contain only the programs: no init script, no configuration, no container runtime, no kernel
modules. Installing and upgrading them starts and restarts nothing. A node also needs at least `containerd`,
`runc`, a service for the kubelet, `failSwapOn: false` with zram, and what the network plugin asks for.

## Before an upgrade

- Take an etcd snapshot. `kubeadm upgrade apply` can move etcd to a newer version too; the way back is then this snapshot.
- Control plane first, then the worker nodes one at a time: a kubelet must never be newer than the API server.
- If the control plane runs on a router with `pppoe-watchdog`, stop it for the upgrade (`/etc/init.d/pppoe-watchdog stop`, `start`
  afterwards): a WAN outage in the middle would reboot the router.
- On OpenWrt, `kubeadm upgrade` needs `--ignore-preflight-errors=SystemVerification`: the kernel has no readable configuration
  (`/proc/config.gz`), so the check fails with `failed to parse kernel config: unable to load kernel module: "configs"`.
- `CoreDNSUnsupportedPlugins` stops `kubeadm upgrade plan` and `apply` when the Corefile uses a plugin option that kubeadm's
  Corefile migration does not know, such as `rewrite ... answer name` (seen from 1.37 to 1.38, CoreDNS 1.15.0). Check in the
  plugin's README for the new CoreDNS version that the option still exists, keep a copy of the ConfigMap
  (`kubectl -n kube-system get configmap coredns -o yaml`), then add the check to the list:
  `--ignore-preflight-errors=SystemVerification,CoreDNSUnsupportedPlugins`. kubeadm then leaves the Corefile as it is.
  Compare a few DNS answers before and after.
- Ignore no other check. `CreateJob` runs a test pod (the pause image, on any schedulable node) and fails when it has not completed
  after 60 s, so somewhere pods cannot start. Find out why before upgrading:
  `kubectl -n kube-system get pods,events | grep upgrade-health-check`.

## Patch releases (1.37.4 to 1.37.5)

Published automatically, installed by you. On the control plane node:

```sh
apk update && apk upgrade kubeadm
export KUBECONFIG=/etc/kubernetes/admin.conf
kubeadm upgrade apply "$(kubeadm version -o short)" --ignore-preflight-errors=SystemVerification
apk upgrade kubelet kubectl          # then restart the kubelet
```

Then each worker node, as in the kubeadm documentation:

```sh
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data     # from any machine with kubectl
kubeadm upgrade node                 # on the node, after upgrading its kubeadm
                                     # then upgrade the kubelet there and restart it
kubectl uncordon <node>
```

On OpenWrt worker nodes the packages are upgraded with `apk upgrade kubeadm` and `apk upgrade kubelet kubectl`, and
`kubeadm upgrade node` needs the same `--ignore-preflight-errors=SystemVerification`. Afterwards `kubectl get nodes` shows
the new version on every node.

A plain `apk upgrade` replaces all programs at once. That is safe within a minor version: the running
kubelet stays until its next restart. Run `kubeadm upgrade apply` afterwards.

## Minor versions (1.37 to 1.38)

The feed has one version at a time and moves to another minor version only by hand. One minor version per step:
`kubeadm` cannot skip one.

1. Upgrade all nodes to the newest patch release and read the release's upgrade notes. Check that the network plugin
   supports the new minor version (for Calico: the release notes of its tigera-operator version).
2. `gh workflow run kubernetes.yml -f minor=1.38`, wait until the `feed` workflow has finished.
3. Take an etcd snapshot (and a snapshot of the VM, if the node is one).
4. On the first control plane node:

   ```sh
   apk update && apk add "kubeadm~1.38"
   export KUBECONFIG=/etc/kubernetes/admin.conf
   kubeadm upgrade plan
   kubeadm upgrade apply "$(kubeadm version -o short)" --ignore-preflight-errors=SystemVerification
   apk add "kubelet~1.38" "kubectl~1.38" "crictl~1.38"          # then restart the kubelet
   ```

5. The worker nodes one at a time as for a patch release, with the packages of the new minor version.

`apk add "<name>~1.38"` replaces the `~1.37` pin in `/etc/apk/world`. The kubelet must never be newer than the API server by
a minor version, so keep this order.

## How updates are published

`.github/workflows/kubernetes.yml` runs every day:

1. `.github/kubernetes-update.sh` compares the package with `stable-<minor>.txt` of dl.k8s.io. A new source
   archive must carry the signature of the Kubernetes release process (cosign), otherwise the run fails.
2. Test build of the whole feed. It stops if a program reports another version or is not static.
3. The new version is committed to `main` and the `feed` workflow publishes it.

`crictl` is not part of the daily check: its releases have no signature. It moves when you start the workflow with a
`minor`. cri-tools has about one release per minor version, some days after Kubernetes; until then such a run stops with
`cri-tools has no release for 1.38 yet`. For a later `crictl` patch release start the workflow with the current minor version.

If a step before the commit fails, `main` and the feed stay as they are and the run is marked as failed. If the
new version is in `main` but not in the feed, start the `feed` workflow by hand. GitHub turns scheduled workflows
off after 60 days without activity in the repository; the Actions page then has a button to enable it again.

## Build and test

```sh
./build.sh
test/lab.sh up && test/lab.sh check kubernetes
```
