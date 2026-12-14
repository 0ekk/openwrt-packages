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

## Patch releases (1.37.4 to 1.37.5)

Published automatically, installed by you. On a control plane node:

```sh
apk update && apk upgrade kubeadm
kubeadm upgrade apply "$(kubeadm version -o short)"
apk upgrade kubelet kubectl          # then restart the kubelet
```

On a worker node use `kubeadm upgrade node` instead of `kubeadm upgrade apply ...`.

A plain `apk upgrade` replaces all programs at once. That is safe within a minor version: the running
kubelet stays until its next restart. Run `kubeadm upgrade apply` afterwards.

## Minor versions (1.37 to 1.38)

The feed has one version at a time and moves to another minor version only by hand. One minor version per step:
`kubeadm` cannot skip one.

1. Upgrade all nodes to the newest patch release and read the release's upgrade notes.
2. `gh workflow run kubernetes.yml -f minor=1.38`, wait until the `feed` workflow has finished.
3. On the first control plane node:

```sh
apk update && apk add "kubeadm~1.38"
kubeadm upgrade plan
kubeadm upgrade apply "$(kubeadm version -o short)"
apk add "kubelet~1.38" "kubectl~1.38" "crictl~1.38"          # then restart the kubelet
```

The kubelet must never be newer than the API server by a minor version, so keep this order.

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
