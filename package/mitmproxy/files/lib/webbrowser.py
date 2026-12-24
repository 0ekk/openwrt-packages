"""Stands in for the standard library's module, which OpenWrt's python3 leaves out: mitmweb imports it."""


class Error(Exception):
    pass


def get(using=None):
    raise Error("no browser on OpenWrt")
