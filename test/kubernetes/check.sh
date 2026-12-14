# kubelet, kubeadm, kubectl and crictl assertions, sourced by `test/lab.sh check` (vm, ok, fail and TOP come from lab.sh).
v=v$(sed -n 's/^PKG_VERSION:=//p' "$TOP/package/kubernetes/Makefile")
out=$(vm 'kubelet --version; kubeadm version -o short; kubectl version --client') || true
[ "$(echo "$out" | grep -cxE "(Kubernetes |Client Version: )?$v")" = 3 ] || fail "versions: $out"
ok "kubelet, kubeadm and kubectl $v run on musl"

c=v$(sed -n 's/^CRICTL_VERSION:=//p' "$TOP/package/kubernetes/Makefile")
out=$(vm 'crictl --version') || true
[ "$out" = "crictl version $c" ] || fail "crictl: $out"
ok "crictl $c runs on musl"

vm 'ls /etc/init.d /etc/rc.d | grep -i kube; pgrep kubelet' | grep -q . && fail "the packages start something"
ok "installing starts nothing"

vm 'rm -rf /tmp/pki; kubeadm init phase certs all --cert-dir /tmp/pki --kubernetes-version '$v' --apiserver-advertise-address 192.168.1.1 >/dev/null 2>&1
	[ -s /tmp/pki/apiserver.crt ]; r=$?; rm -rf /tmp/pki; exit $r' || fail "kubeadm cannot create certificates"
ok "kubeadm creates the cluster certificates"
