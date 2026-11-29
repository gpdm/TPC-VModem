function FindProxyForURL(url, host) {
    if (host == "visp.test" || shExpMatch(host, "*.visp.test")) {
        return "DIRECT";
    }

    return "PROXY 100.64.255.180:3128";
}
