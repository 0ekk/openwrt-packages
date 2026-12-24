"""Stands in for the mitmproxy-linux wheel: mitmproxy_rs imports it when it is loaded.

The wheel only has the eBPF program of mitmproxy's "local" mode, which needs a nightly Rust to build.
"""

from pathlib import Path


def executable_path() -> Path:
    raise FileNotFoundError("the local mode of mitmproxy is not available on OpenWrt")
