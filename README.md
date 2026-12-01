# TPC-VModem

TPC-VModem is a virtual Hayes compatible modem implementation intended to run on a Raspberry Pi and provide dial up style connectivity to retro computers over a serial connection.

This project was inspired by the excellent [Virtual Modem guide by Steptail](https://www.steptail.com/guides:virtual_modem) and builds on the original scripts, extending their functionality a bit.

The original implementation provides a simple and clever way to accept Hayes commands, map dialed numbers to scripts, and hand a connection over to `pppd`.

TPC-VModem takes that idea further.

The goal is not only to make the connection work, but to make it feel a little more like using a real modem, that is *with sound*!

And what's more fun than a Raspberry Pi emulating one modem?
Right, *a Raspberry Pi emulating many modems*!

And what is even more fun than that?
When it brings along an entire virtual ISP!

## Changes From Original VModem

* Added dial tone, DTMF, ringback and a V.34 handshake.
* Added a central audio daemon, including PPP line noise based on the recorded data stream.
* Added dynamic USB serial adapter handling and multiple modem instances via udev and systemd.
* Added per port modem configuration, CNI address allocation and PPP traffic shaping.
* Added `setup.sh` to install the dependencies and system services.
* Kept the original number based script routing, however enforces `ppp.sh` as the default in absence of a more specific script.
* Include a virtual ISP infrastructure, e.g. to add a transparent HTTP proxy, or a BBS server.


## Overall Architecture

TPC-VModem 2.0 supports multiple USB serial adapters.
Each adapter gets its own modem instance, while networking and audio are shared between them.

```text
        USB serial adapter (ttyUSB* / ttyACM*)
                        |
                    udev / systemd
                        |
                  vmodem@.service
                        |
                      vmodem.sh
                    (Hayes / ATD)
                        |
               +--------+---------+
               |                  |
               v                  v
         Dialing audio       NUMBER.sh or ppp.sh
               |                  |
               |                 pppd
               |                  |
               |              Record FIFO
               |                  |
               +--------+---------+
                        |
                   Unix socket
              /run/vmodem/sound.sock
                        |
             vmodem-soundd.service (alias)
                        |
                        |
             Selected audio backend
                        |
          +-------------+------------+
          |                          |
   vmodem-soundd_pigpio.service  vmodem-soundd_lgpio.service
          |                          |
   vmodem-soundd_pigpio.py       vmodem-soundd_lgpio.py
          |                          |
       pigpiod                  GPIO character device
          |                          |
          +-------------+------------+
                        |
                      GPIO18
                        |
                      Speaker

  vmodem-network.service:   IP forwarding / NAT / Firewall
  CNI host-local:           PPP address allocation
  vmodem-shaper.sh:         PPP traffic shaping
```

* The `99-vmodem.rules` udev rules start `vmodem@ttyUSB0.service`, `vmodem@ttyUSB1.service` and so on when adapters appear. The modem instances depend on `vmodem-network.service` and `vmodem-soundd.service`. The sound daemon service name is a systemd alias pointing to the selected backend. Only the pigpio variant depends on `pigpiod.service`. systemd starts those shared services when needed. Removing a USB serial adapter stops its vmodem instance.

* `vmodem.sh` handles Hayes commands, modem settings and dialing. A number specific `NUMBER.sh` takes precedence, otherwise the call is handed over to `ppp.sh`.

* `ppp.sh` uses `CNI host-local` to allocate a separate IP address for each connection,
then starts `pppd`. The PPP hooks in `vmodem-shaper.sh` apply the selected modem
profile's upstream and downstream rates to each PPP interface.

* `vmodem-network.service` manages shared IP forwarding, NAT and the Virtual ISP network infrastructure.

### Network

#### Subscriber Network (PPP Clients)

The PPP subscriber network allocates `100.64.254.0/24` from the RFC 6598 shared address space.
A very leightweight IPAM built on `CNI host-local` manages dynamic PPP address allocations in the `100.64.254.2` to `100.64.254.254` range.
`100.64.254.1` is reserved as gateway address.

Using the RFC 6598 address space instead of a common RFC 1918 reduces the
chance of address overlap with the local LAN, and is generally applicable to an ISP operation, even if we're talking only about an "emulated" ISP here.

```text
  Retro computers             Raspberry Pi
                             (virtual ISP)
  +---------------+       +------------------+
  | PPP client    |--PPP--|                  |
  | 100.64.254.2  |       | Gateway          |
  +---------------+       | 100.64.254.1     |        +------------------+
                          |                  |--NAT-->| LAN / Internet   |
  +---------------+       |                  |        +------------------+
  | PPP client    |--PPP--|                  |
  | 100.64.254.3  |       +------------------+
  +---------------+
```

#### Virtual ISP Network

Likewise, the RFC 6598 shared space `100.64.255.0/24` address range is reserved for virtual ISP infrastructure.
NetworkManager manages the service addresses on the `visp0` dummy interface.
Firewall rules permit subscribers to access these services and block external access.

Currently, the following services are registered:

| Address | Service | Description |
|---------|---------|-------------|
| 100.64.255.53/32 | DNS resolver (UDP+TCP/53) | Regular DNS resolution through the system's upstream resolvers, plus local vISP hostname records |
| 100.64.255.153/32 | DNS proxy (UDP+TCP/53) | Returns synthetic `192.0.2.1` for non-exempt IPv4 names; nftables redirects their HTTP traffic to Squid |
| 100.64.255.180/32 | HTTP proxy (TCP/80 explicit; TCP/3128 intercepted) | Squid forwards HTTP traffic to ProtoWeb parent proxies |
| 100.64.255.80/32 | HTTP server (TCP/80) | Provides the vISP landing web page |

Both DNS services are independent `dnsmasq` instances (`vmodem-dns@dnsresolver` and `vmodem-dns@dnsproxy`), started and stopped together with the `vmodem-network.service` shared network service.
They are mandatory infrastructure: modem instances require both and advertise either `100.64.255.53`, or `100.64.255.153` in transparent proxy mode, to the connected computer as part of the PPP IPCP negotation.
Both instances use the system's configured upstream resolvers and share the local hostname records in `/opt/vmodem/etc/dnsmasq/hosts`.
The local DNS resolver is available to all subscribers, regardless of their transparent proxy setting.

The vISP landing page is served by lighttpd at `http://www.visp.test` (or `http://100.64.255.80/`),
and also supports HTTP/1.0 clients. The web server is managed with the `vmodem-network.service` shared network
service and is installed on all supported platforms.

Squid is installed from the Raspberry Pi OS repository and managed by the
shared network service. It provides the explicit proxy on port 7851 and accepts
intercepted traffic on port 3128. Historical requests outside the direct-access
domains are forwarded to ProtoWeb without requiring public DNS resolution for
the historical hostname.

A local proxy PAC script is provided for automated proxy configuration for browsers supporting this.
It can be accessed when connected via `www.visp.test/proxy.pac` (or `100.64.255.80/proxy.pac`).

#### Transparent HTTP Proxy

Now, what if your browser doesn't support HTTP proxies?

TPC-VModem uses Squid to provide transparent access to [ProtoWeb](https://protoweb.org/), without having to configure a proxy in the browser.

The option is disabled by default. Enable *Transparent DNS/HTTP Proxy* in the PPP configuration menu for the respective modem. On the next dial, the client is offered the DNS proxy at `100.64.255.153`. It returns synthetic address `192.0.2.1` for non-exempt IPv4 names; nftables DNATs their TCP port 80 traffic to Squid at `100.64.255.180:3128`. Local vISP records and names listed in `/opt/vmodem/etc/dnsmasq/exemptions.conf` resolve normally, while HTTP destinations listed in `/opt/vmodem/etc/nftables/proxy_exempt.nft` bypass interception.

Squid sends non-exempt requests to `wayback.protoweb.org:7851`, with
`wayback2.protoweb.org:7851` as its fallback parent.

Squid accepts HTTP/1.0 requests. Transparent clients must send an HTTP `Host`
header because the shared synthetic address alone cannot identify the original
hostname. Native FTP and HTTPS are not supported by the transparent HTTP proxy.

### Sound

All audio is generated directly through Raspberry Pi GPIO18. No sound card is needed.

Two audio backends are available during the transition from pigpio to lgpio:

* `vmodem-soundd_pigpio.py` uses pigpiod and hardware timed DMA waveforms.
* `vmodem-soundd_lgpio.py` uses software timed waveforms through the native Linux GPIO character device interface, without requiring an additional GPIO daemon.

| Platform | Default backend | Alternative |
|----------|-----------------|-------------|
| Debian 12, Raspberry Pi generations 1 to 4 | pigpio | lgpio |
| Debian 12, Raspberry Pi generation 5 | lgpio | None |
| Debian 13 | lgpio | None |

The installer also selects lgpio on unrecognized hardware rather than assuming pigpio compatibility. This does not imply support for arbitrary hardware.

The lgpio backend is still awaiting hardware validation, particularly audio timing on the Raspberry Pi 1 and first generation Zero models. On Raspberry Pi 5, GPIO controller selection also needs verification: lgpio currently defaults to chip 0 and supports the `VMODEM_GPIO_CHIP` environment variable as an override.

The V.34 handshake uses a prepared audio cache with either backend. Both implementations provide the central audio daemon behaviour, including dial tone, DTMF, ringback, V.34 handshake and the PPP noise reader. Clients communicate through `/run/vmodem/sound.sock`. The active daemon owns GPIO18 and makes sure only one sound sequence uses it at a time. If the audio output is busy, PPP recording can continue without sound.

During PPP, `pppd` writes its record stream into a FIFO. The daemon reads that stream and uses the traffic to influence the simulated modem noise. After the sound has stopped, the reader keeps draining the FIFO until the PPP session ends. Otherwise `pppd` could get stuck writing to it.

And yes, the `Hayes ATM*` commands are fully honored.

| Hayes Command | Dial Tone | DTMF | Ringback | Handshake | PPP Line Noise |
|---------------|-----------|------|----------|-----------|----------------|
| `ATM0` | No | No | No | No | No |
| `ATM1` (default) | Yes | Yes | Yes | Yes | 4 seconds (configurable)* |
| `ATM2` | Yes | Yes | Yes | Yes | Continuous* |
| `ATM3` | No | No | Yes | Yes | No |

*Continuous PPP line noise is available only with one active modem and live synthesis. With multiple modems, PPP line noise audio is limited to 2 seconds, even in ATM2 mode.
The original Raspberry Pi 1, Zero and Zero W use a precomputed PPP noise cache for performance reasons, limiting playback to 6 seconds with one modem. The Zero 2 W and Raspberry Pi 2 or newer use live synthesis and can provide continuous PPP audio with one modem.

ISDN profiles do not generate analog modem audio, regardless of the ATM setting (ATM0 is enforced).

For testing there is also `vmodem-soundctl.sh`, a small shell client for the audio socket. It can play individual effects and test the exclusive audio lease, without establishing a modem connection:

```bash
cd /opt/vmodem/bin
sudo ./vmodem-soundctl.sh dialtone 2
sudo ./vmodem-soundctl.sh dtmf 12345
sudo ./vmodem-soundctl.sh v34
sudo ./vmodem-soundctl.sh acquire
```

Both sound daemon implementations provide two explicit modes: `--daemon` runs the server in the foreground (normally started by systemd), and `--prepare-noise-cache` prepares the shared PPP noise cache for Raspberry Pi 1 and first generation Zero models. Setup prepares the cache automatically when needed.

For manual testing, stop all modem instances and the systemd managed sound daemon before launching a foreground daemon. Otherwise the two daemons would compete for the same socket and GPIO output. Use only the commands for your selected backend. The pigpio backend requires `pigpiod.service` to be running.

For pigpio:

```bash
sudo python3 /opt/vmodem/libexec/vmodem-soundd_pigpio.py --prepare-noise-cache
sudo python3 /opt/vmodem/libexec/vmodem-soundd_pigpio.py --daemon
```

For lgpio:

```bash
sudo python3 /opt/vmodem/libexec/vmodem-soundd_lgpio.py --prepare-noise-cache
sudo python3 /opt/vmodem/libexec/vmodem-soundd_lgpio.py --daemon
```

Cache preparation is optional unless the platform requires it and the cache is missing. Stop the foreground daemon before restarting the modem instances.

## Required Hardware

Besides a Raspberry Pi and a retro computer with a serial port, you'll need:

* A USB to RS232 serial adapter, preferably FTDI based.
* A **fully wired null modem cable**, including the handshake signals (RTS/CTS, DTR/DSR and DCD). A simple three wire cable is not sufficient.
* For audio output: 1 x 8ohm 1/4W speaker, 1 x 1N4148 diode, 1 x 47ohm resistor, 1 x 1kohm resistor, 1 x 2N5551 transistor connected to GPIO18 using the circuit shown below.

### USB Serial Adapters

Not all USB serial adapters behave equally well, especially on the older Raspberry Pis.

| Chipset | Recommendation | Notes |
|---------|----------------|-------|
| FTDI FT232R / FT232RL | **Preferred** | Reliable Linux driver (`ftdi_sio`). My first choice. |
| Silicon Labs CP2102 / CP2104 | Good alternative | Well supported by the `cp210x` driver. |
| WCH CH340 / CH341 | Usable | Supported by Linux, but compatibility should be tested. |
| Prolific PL2303 | Not recommended | Some older revisions and clones can cause problems with serial communication. |

I'd recommend using a genuine FTDI adapter, particularly when running TPC-VModem on a Raspberry Pi 1 or 2.

### Prolific Adapters and Older Raspberry Pis

The Raspberry Pi 1, 2, 3 and Zero families use an older USB controller which can be sensitive to certain USB serial devices.

If you experience dropped characters, stalled serial communication or unreliable PPP connections with a Prolific adapter, the following kernel parameters may help:

```text
dwc_otg.fiq_fsm_enable=0 dwc_otg.nak_holdoff=1
```

Add them to `/boot/firmware/cmdline.txt` on Raspberry Pi OS Bookworm, keeping everything on a **single line**, then reboot.

These settings affect the USB controller and are a workaround, not a universal fix. They are not needed for the normal USB ports on Raspberry Pi 4.

If possible, try a different USB serial adapter first.

**One more thing:** Make sure your null modem cable actually carries the handshake signals. Many cheap cables only connect TX, RX and GND. They may work with a terminal but cause problems when modem control signals are involved.

### Wiring Diagram for Speaker via GPIO

All audio is emitted through a simple speaker connected to GPIO.
No extra hardware like an audio hat is required.

But you must do some soldering. Schematics below.
I'm lazy, so it's just some cheap ASCII art, sorry!

```text
Raspberry Pi GPIO Pins:

Pin  2: +5V
Pin  6: GND
Pin 12: GPIO 18


                   +5V (Pin 2)
                        |
                   [ R 47ohm ]
                        |
               +--------+--------+
               |                 |
               |              Cathode
               |               (Ring)
               |                 |
            Speaker           1N4148
            8R / 0.5W            |
               |               Anode
               |                 |
               +--------+--------+
                        |
                        C
                     +-----+
                     |     |
GPIO 18 --[ R 1K ]---| B   | 2N5551
(Pin 12)             |     |
                     +-----+
                        E
                        |
                   GND (Pin 6)
```


An optional 47 kOhm pull-down resistor between the transistor's
`base` (*B*) and `emitter` (*E*) helps keep the speaker silent while GPIO18
is not yet configured, particularly during system startup.

It's not strictly required, but if you hear some unexpected clicking noise,
this may help.

```text
 GPIO18 (Pin 12)
       |
      [1k]
       |
       +------------ B
       |             |
     [47k]         2N5551
       |             |
       +------------ E
       |
      GND
```


## Installation

**Current platforms:** Raspberry Pi OS based on Debian 12 (Bookworm) or Debian 13 (Trixie).

TPC-VModem provides a setup script which does the heavy lifting for you:

```bash
cd /tmp
wget https://raw.githubusercontent.com/gpdm/TPC-VModem/refs/heads/v2/setup.sh
sudo bash setup.sh
```

The script clones the project into `/opt/vmodem`, checks dependencies, selects the appropriate audio backend, and symlinks the systemd services and udev rules from `/opt/vmodem/etc/` into the system directories. Modem instances are started when a supported USB serial adapter is detected.

The lgpio dependency is installed on both Debian versions. The pigpio dependencies and its systemd unit are installed only on compatible Raspberry Pi generations running Debian 12. Debian 13 and generation 5 platforms use lgpio exclusively and do not require pigpiod.

Updating an existing installation works the same way: rerunning `setup.sh` performs a `git pull` in `/opt/vmodem` and refreshes the system integration. An existing backend selection is preserved if supported. After upgrading from Debian 12 to Debian 13, rerun `setup.sh` to migrate to lgpio. Existing systemwide pigpio packages are not automatically uninstalled.

Although a plain `git pull` updates files referenced by existing symlinks, it does not install new dependencies or migrate service aliases. Rerun `setup.sh` for updates involving dependencies or system integration. Be aware that setup can interrupt active modem connections.


## Runtime Configuration

Individual adapter settings can be changed from the serial terminal or the Linux console. Global configuration, including WiFi and audio backend selection, is only available from the Linux console or an interactive SSH session.

Use `ATI` to display system uptime, network interfaces and the current modem settings.
`HELP` lists the supported commands.
Type `SETUP` at the modem prompt to enter config mode.

For the full configuration menu from the Linux console or SSH, run:

```bash
sudo bash /opt/vmodem/bin/vmodem-config.sh
```

The console asks which connected adapter to configure when opening a per-port
submenu; serial `SETUP` uses its own port.

Settings load from `/opt/vmodem/etc/defaults.conf`, then optional
`etc/defaults.conf.local`, then `etc/portconfig/`. Script-side fallbacks cover missing
settings. Menu saves write only overrides: global changes to `defaults.conf.local`,
per-port changes to `etc/portconfig/`. Returning a setting to its inherited value
removes the override. Use one configuration session at a time.

```text
System Setup
============

1. Global Wi-Fi settings          (if available)
2. Global modem defaults          (if available)
3. Global LCP, PPP & IP defaults  (if available)
4. Global audio backend           (if available)
5. Per-port modem settings
6. Per-port LCP & PPP defaults
0. Exit

Enter your selection:
```

Serial `SETUP` only offers options 5 and 6 and applies them to the current adapter.

Configurations are stored in `/opt/vmodem/etc/portconfig/` and tied to the **physical USB port** (the udev `ID_PATH`), not the serial adapter itself. You can replace an adapter in the same port and keep its settings. Moving it to another port gives it that port's configuration instead. The `ttyUSB0` / `ttyUSB1` numbering is not used to identify the saved configuration.

Global changes apply after modem instances restart. On exit after saving, the
console offers to restart all running instances, which drops active connections.
You can instead restart later, or unplug and reconnect a specific USB adapter.

### Modem Defaults Configuration

The default serial baud rate is **57600**, and the default modem profile is **V.34bis** (33600/33600 bps). The baud rate controls the serial link between the retro computer and the Raspberry Pi.

Choose the serial baud rate first, then select a modem profile. Only profiles supported by the selected baud rate are shown.

The modem profile determines the emulated connection speed as per the table below:

| Profile | Modem Standard | Downstream (bps) | Upstream (bps) | Minimum DTE Baud Rate |
|---------|----------------|-----------------:|---------------:|----------------------:|
| V21 | V.21 | 300 | 300 | 9600 |
| V22 | V.22 | 1200 | 1200 | 9600 |
| V22BIS | V.22bis | 2400 | 2400 | 9600 |
| V32 | V.32 | 9600 | 9600 | 19200 |
| V32BIS | V.32bis | 14400 | 14400 | 19200 |
| V34 | V.34 | 28800 | 28800 | 38400 |
| V34BIS | V.34bis | 33600 | 33600 | 57600 |
| V90 | V.90 | 56000 | 33600 | 115200 |
| X2 | X2 | 56000 | 33600 | 115200 |
| K56flex | K56flex | 56000 | 33600 | 115200 |
| V92 | V.92 | 56000 | 48000 | 115200 |
| ISDN64 | ISDN 64k | 64000 | 64000 | 115200 |
| ISDN128 | ISDN 128k | 128000 | 128000 | 230400 |

Please note that TPC-Vmodem does net yet emulate handshakes audio other than V.34.
For now, you'll always hear a V.34 handshake for every profile.

If either per-port setting changes through serial `SETUP`, the modem saves the configuration and restarts after **10 seconds**.
If you changed the baud rate, remember to change it on your terminal and modem settings as well.

### PPP Configuration

Global and per-port menus contain the PPP options below.
Per-port PPP changes made through serial `SETUP` apply on the next dial.
These are the defaults:

```text
Global LCP, PPP & IP defaults
=============================

1. Proxy ARP : 0
2. Transparent DNS/HTTP Proxy : 0
3. PPP Debug : 0
4. Traffic Statistics : 1
5. Statistics Interval : 60
6. LCP Echo Interval : 10
7. LCP Echo Failures : 3
8. Modem Control (DCD) : 1
9. Subscriber Isolation : 1
10. Subscriber LAN Access : 0
0. Save and return

Enter your selection:
```

| Setting | What it does |
|---------|--------------|
| Proxy ARP | Enables `pppd` proxy ARP. Usually not needed with NAT. |
| Transparent DNS/HTTP Proxy | Enabled transparent proxying of TCP/UDP:53 and TCP:80 to dnsmasq and squid proxy. Use this only for clients which don't support native proxying. |
| PPP Debug | Enables additional `pppd` debugging output. |
| Traffic Statistics | Prints traffic shaping statistics to the journal. |
| Statistics Interval | How often the statistics are printed, in seconds. |
| LCP Echo Interval | Time between PPP LCP echo requests. `0` disables them. |
| LCP Echo Failures | Number of unanswered LCP echoes before the connection is considered lost. |
| Modem Control (DCD) | Uses modem control signals with `pppd`, or local mode when disabled. |
| Subscriber Isolation | Permits or Denies (default) communication between PPP clients. |
| Subscriber LAN Access | Global only. `0` denies access to RFC1918 networks (default), `1` permits it. `2` is reserved for future custom policies. |


## Audio Backend Selection

On Debian 12 installations with pigpio support, you can switch between the two audio backends using systemd. No additional configuration menu or flag file is needed. Debian 13 and Raspberry Pi generation 5 installations use lgpio exclusively.

Stop all modem instances before switching, as active PPP connections will be interrupted. For example:

```bash
sudo systemctl stop 'vmodem@*.service'
```

Switch from pigpio to lgpio:

```bash
sudo systemctl disable --now vmodem-soundd_pigpio.service
sudo systemctl enable vmodem-soundd_lgpio.service
```

Switch from lgpio back to pigpio:

```bash
sudo systemctl disable --now vmodem-soundd_lgpio.service
sudo systemctl enable vmodem-soundd_pigpio.service
```

Only enable one backend at a time. The `Alias=` directive creates the common `vmodem-soundd.service` alias automatically. There is no need to start the audio daemon separately; modem instances start it through their service dependency.

Restart the desired modem instances, for example `sudo systemctl start vmodem@ttyUSB0.service`, or reconnect the USB serial adapters.

To check which backend is selected:

```bash
systemctl show vmodem-soundd.service -p Id --value
```

## Debugging

All TPC-VModem services use a separate journald namespace called `vmodem`.
It's by default limited to 100 MB, to not take up too much disk space on the RPi's SD card.

```bash
# All TPC-VModem logs
journalctl --namespace=vmodem -f

# One modem instance
journalctl --namespace=vmodem -u 'vmodem@ttyUSB0.service' -f

# Shared network service
journalctl --namespace=vmodem -u vmodem-network.service

# Audio daemon (both backend unit names)
journalctl --namespace=vmodem \
    -u vmodem-soundd_pigpio.service \
    -u vmodem-soundd_lgpio.service -f

# Journal disk usage
journalctl --namespace=vmodem --disk-usage
```

To check which services are running:

```bash
systemctl status 'vmodem@ttyUSB0.service'
systemctl status vmodem-soundd.service
```

There is also a little hacky status script, `vmodem-status.sh`, which collects the current service status, network configuration, firewall tables, listening sockets, USB serial devices and recent network service journal entries in one go:

```bash
sudo bash /opt/vmodem/bin/vmodem-status.sh
```

It's particularly useful when troubleshooting the virtual ISP infrastructure or checking which audio backend is running. Run it with root privileges to include firewall and socket details.

## Acknowledgements

TPC-VModem builds upon the original VMODEM work by Oliver Molini, created between 2020 and 2022.

Thanks also go to Billy Stoughton II for bug fixes and contributions to the original project, and to Hamish for helping test Windows 2000 compatibility.

An additional thanks goes to Sergey Evstegneiev for implementation the V.34 modem handshake generator.

## License

The original VMODEM implementation is licensed under the Creative Commons Attribution NonCommercial ShareAlike 4.0 International license.

TPC-VModem is distributed under the same license.

## References

* Original [Virtual Modem guide](https://www.steptail.com/guides:virtual_modem)
* Original [Virtual Modem scripts](https://www.steptail.com/guides:virtual_modem:script)
* Original [V.34 handshake generator by serg123e](https://github.com/serg123e/v34handshake)
