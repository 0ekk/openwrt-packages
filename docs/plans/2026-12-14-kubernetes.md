# kubelet, kubeadm, kubectl and crictl packages with automatic patch releases

## Rationale

A kubeadm control plane on an OpenWrt router needs `kubelet`, `kubeadm` and `kubectl`, and `crictl` to look at and stop
containers when the API is down. OpenWrt has no packages for them. Copying the official binaries works, but `kubelet` then needs a copy of glibc on a musl system, and every
upgrade is a manual download without a version record. With packages the router installs and upgrades them like
everything else, and the monthly patch releases arrive without manual work.

## Decisions

| Topic | Decision | Why |
|---|---|---|
| Source | Official `kubernetes-src.tar.gz`, built with the release's own `hack/make-rules/build.sh` and `KUBE_STATIC_OVERRIDES=kubelet` | Build tags and version data come from upstream and stay right in later releases. Upstream supports the static kubelet through this variable; `kubeadm` and `kubectl` are static anyway |
| Go | The Go release named in the archive's `.go-version`, as a second download with its own hash | Same compiler as the official build. The SDK's Go is older (25.12.5: 1.26.4, 25.12.6: 1.26.9, release: 1.26.11), must be bootstrapped first, and a later minor version may need a newer one |
| Offline build | `GOPROXY=off`, `GOTOOLCHAIN=local` | Everything that is compiled is in the two verified archives |
| `crictl` | Fourth package of the same Makefile with its own version, release and hash; built with the same Go release | cri-tools has no archive with a fitting toolchain of its own, and one file keeps the update a single commit |
| Updates of `crictl` | Only together with a minor version given by hand | Its releases have no signature, only hashes from the same place, so nobody would notice a replaced archive in an unattended run. 1.32 to 1.37 had one release each, so little is missed |
| Checks in the build | The programs run on the build host and must report the packaged version; `readelf` must find no interpreter | Releases are published without a person looking at them |
| Contents | Programs only. `kubelet` depends on `mount-utils` | An init script depends on the container runtime, disks and data directories of the node. No service also means that an upgrade restarts nothing, which `kubeadm` upgrades require |
| Updates | Daily workflow, patch releases of the packaged minor version, published without review. Minor versions by hand (`workflow_dispatch` with `minor`) | Decided by the user. The router installs nothing by itself. A minor version needs the upgrade notes and one step at a time |
| Pin on the router | `apk add "kubelet~1.37"` | The feed has one version only. Without the pin `apk upgrade` could install a kubelet that is newer than the API server |
| Trust in a new release | `cosign verify-blob` with the identity of the Kubernetes release process; the cosign binary is pinned by hash | The hash comes from the same server as the archive, so it proves nothing about the origin. The signature does |
| Order in the workflow | Test build first, commit second, then start `feed.yml` | A release that does not build must not block the other packages in `main` |
| Permissions | The build job can only read. The new Makefile is a job output that is fixed before the build; only the second job, which runs no downloaded code, may write | The build runs third-party code |
| Commit | GitHub contents API with the old file's blob id | No git credentials in the job, a concurrent change is refused, and GitHub signs commits made through its API |

Rejected: the official binaries plus a glibc package (a second C library to maintain on the router), `golang/host`
of the packages feed (see Go), a pull request per release (one more manual step per month, the install step is manual already).

## Impact

- The feed grows by about 67 MB per release file in `sdk/`, about 165 MB of the 1 GB limit of GitHub Pages now.
- A new patch release costs two full builds, the test build and `feed.yml`. Both are only started by a new version.
- `feed.yml` republishes the other packages with new hashes, as for every push.
- Supply chain: new trust in dl.k8s.io and go.dev (hashes), the Kubernetes release identity (cosign), one GitHub release of
  cosign, and the GitHub repository of cri-tools (hash taken when the version changes).
- `kubernetes.yml` has `contents: write` and `actions: write` in its second job.
- Only x86_64: the Go download and the checks in the build need a build host of the target's architecture.
- Without cgo the kubelet uses Go's resolver and user lookup instead of glibc's.

## Implementation record

- `package/kubernetes/Makefile`, `.github/kubernetes-update.sh`, `.github/workflows/kubernetes.yml`,
  `test/kubernetes/check.sh`, [docs/kubernetes.md](../kubernetes.md), README.
- `build.sh`, `feed.yml` and `feed-site.sh` are unchanged.

### Verification (2026-12-14)

- `./build.sh` completes for both SDKs, for 25.12.6 with the final Makefile; with it the 25.12.5 SDK built this package only.
  Package sizes: kubelet 19.6, kubeadm 19.2, kubectl 18.2, crictl 10.2 MB. Kubernetes compiles in 40 s on 20 threads (8 CPU minutes).
- `V=s ./build.sh` failed at first: the release's scripts read `V` as a number. The Makefile removes it from the environment.
- With a wrong expected version the build stops and makes no package.
- `kubernetes-update.sh`: no change when current; from 1.37.1, and from 1.36.8 with crictl 1.36.0 and the argument 1.37, it writes
  exactly the Makefile made by hand; without an argument it leaves an old crictl alone; it refuses an older version, a malformed
  and an unknown minor version, a minor version without a cri-tools release, and a failed signature check, each without a change
  to the file.
  cosign accepts the 1.37.4 archive and refuses a changed archive and another identity.
- `actionlint` has no findings for the workflows.
- `test/lab.sh check kubernetes` on a fresh 25.12.5 VM: 4 of 4.
- Lab cluster (router, control plane, LAN worker) with a feed signed by a throwaway key, first without crictl: cluster moved to
  the router with the 1.37.3 packages; with a 1.38.0 in the feed `apk upgrade` kept 1.37.3; with 1.37.4 in the feed `apk upgrade kubeadm`,
  `kubeadm upgrade apply`, `apk upgrade kubelet kubectl` and a restart gave a 1.37.4 node. The running kubelet was not
  touched by the package upgrade. All network and cluster checks passed afterwards and after a reboot. Repeated with a new
  cluster and all four packages: move and reboot, all checks passed.
- Not tested: both jobs of the workflow on GitHub (the commit through the API, its signature, starting `feed.yml`), an upgrade
  to a real new minor version, the 25.12.6 packages on a router. The first two have been tested since; see Verification (2026-12-17).

### Verification (2026-12-17)

- A real cluster's control plane on an OpenWrt router went from 1.37.4 to 1.38.0 with the feed's packages, as in
  [docs/kubernetes.md](../kubernetes.md). `kubeadm upgrade plan` stopped at `CoreDNSUnsupportedPlugins`: the Corefile uses
  `rewrite ... answer name`, which the CoreDNS 1.15.0 README still documents. With that check ignored as well, `apply` took
  about 5.5 minutes, moved etcd to 3.7.3-0 and CoreDNS to 1.15.0, and left the Corefile unchanged. DNS answers and the cluster
  checks were the same before and after. `CreateJob` passed. The docs now describe when to ignore this check.
- Both jobs of `kubernetes.yml` on GitHub, started with `gh workflow run kubernetes.yml -f minor=1.38` on 2026-12-16: `build`
  took 55 minutes, `publish` committed the Makefile through the API (`Update to Kubernetes 1.38.0, crictl 1.38.0`, shown by
  GitHub as verified) and started `feed.yml`, which succeeded. The router above installed its 1.38.0 packages from that feed.
- Still not tested: the 25.12.6 packages on a router (that router runs 25.12.5).
