# TPC-VModem 2.0

TPC-VModem 2.0 is a virtual Hayes compatible modem implementation intended to run on a Raspberry Pi and provide dial up style connectivity to retro computers over a serial connection.

This project was inspired by the excellent [Virtual Modem guide by Steptail](https://www.steptail.com/guides:virtual_modem) and builds on the original scripts.

The original implementation provides a simple and clever way to accept Hayes commands, map dialed numbers to scripts, and hand a connection over to `pppd`.

With [TPC-VModem 1.7.2](https://github.com/gpdm/TPC-VModem/tree/v1), the goal was not only to make the connection work, but to make it feel a little more like using a real modem, that is *with sound*!

Version 2.0 takes that idea considerably further.

Because what's more fun than a Raspberry Pi emulating one modem?
Right, *a Raspberry Pi emulating many modems*!

And what is even more fun than that?

When it brings along an entire virtual ISP!

For less powerful systems, such as the original Raspberry Pi, or for those who simply want a standalone virtual modem without all the additional bells and whistles, version 1.7.2 remains available.

## Changes From Original VModem

* Added realistic modem sound emulation, including dial tone, DTMF dialling, ringback and modem handshakes.
* installer support

## What's New in Version 2.0

* Added support for Raspberry Pi OS based on Debian 13 (Trixie).
* Introduced a central audio daemon, including PPP line noise based on the recorded data stream.
    * Added support for both `pigpiod` (Debian 12) and `lgpio` (Debian 12 and 13).
    * Extended modem sound emulation to support pulse dialling.
* Added dynamic USB serial adapter hotplug handling and multiple modem instances via udev and systemd.
* Separated the serial DTE baud rate from the emulated modem connection speed, including asymmetric upstream and downstream rates.
* Added individual modem configuration for each serial port.
* Introduced dynamic PPP address allocation using CNI.
* Added PPP traffic shaping and *experimental* latency and jitter simulation.
* Added support for hybrid analogue and ISDN modem emulation, inspired by the ZyXEL Omni.Net LCD Plus and Elite 2864i modem/TA hybrids.
* Introduced a virtual ISP infrastructure with DNS, HTTP proxy, web and FTP services.
* Added an interactive CLI configuration menu.
* Added a CLI status utility for service inspection.

## Required Hardware

Besides a Raspberry Pi and a retro computer with a serial port, you'll need:

* A USB to RS232 serial adapter, preferably FTDI based.
* A **fully wired null modem cable**, including the handshake signals (RTS/CTS, DTR/DSR and DCD). A simple three wire cable is not sufficient.
* For audio output: 1 x 8ohm 1/2W speaker, 1 x 1N4148 diode, 1 x 47ohm resistor, 1 x 1kohm resistor, 1 x 2N5551 transistor connected to GPIO18 using the circuit shown below.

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

## Client Compatibility

PPP connectivity has been successfully initialized with the following client configurations:

| Operating System | Dialer / TCP/IP Software | Modem Driver |
|------------------|--------------------------|--------------|
| DOS | Arache 1.0 - 1.3, with EPPP | Hayes compatible modem |
| DOS | DR-WebSpyder with built-in dialer | Hayes compatible modem |
| Windows 3.1 | Trumpet Winsock 3.0 revision D | Hayes compatible modem |
| Windows 95 OSR 2.5 | Dial Up Networking 1.4 | Standard 28800 bps Modem |
| Windows 98 | Integrated Dial Up Networking | Standard 9600 bps Modem |
| Windows 98 | Integrated Dial Up Networking | Standard 33600 bps Modem |
| Windows 98 | Integrated Dial Up Networking | Standard 56000 bps V.90 Modem |
| Windows 98 | Integrated Dial Up Networking | Standard 56000 bps X2 Modem |
| Windows 98 | Integrated Dial Up Networking | Standard 56000 bps K56flex Modem |
| Windows 2000 | Integrated Dial Up Networking | Standard 19200 bps Modem |

Other operating systems and PPP implementations may work as well, but have not necessarily been tested.

## Installation

**TPC-VModem is only supported on Raspberry Pi OS based on either Debian 12 (Bookworm) or Debian 13 (Trixie).**

TPC-VModem provides a setup script which does the heavy lifting for you:

```bash
cd /tmp
wget https://raw.githubusercontent.com/gpdm/TPC-VModem/refs/heads/v2/setup.sh
sudo bash setup.sh
```

The script clones the project into `/opt/vmodem`, checks dependencies, selects the appropriate audio backend, and symlinks the systemd services and udev rules from `/opt/vmodem/etc/` into the system directories. Modem instances are started when a supported USB serial adapter is detected.

See [Sound](#sound) for the audio backend supported on your platform.

Updating an existing installation works the same way: rerunning `setup.sh` performs a `git fetch` into `/opt/vmodem` and refreshes the system integration. Existing configuration and FTP archive content are retained.

Although a plain (that is: you run it manually) `git pull` updates files referenced by existing symlinks, it does not install new dependencies or migrate service aliases.
Please do use `setup.sh` for updates involving dependencies or system integration. Be aware that setup will restart services and thus interrupt any active modem connections.

## Runtime Configuration

Individual adapter settings can be changed from the serial terminal (e.g. through Hyper Terminal, or a similar terminal emulator) or locally on the Linux console.
Global configuration, including WiFi and audio backend selection, is only available from the Linux console or an interactive SSH session.

When connected through a serial terminal emulator, you can use Hayes commands, such as:

* `ATI` to display system uptime, network interfaces and the current modem settings.
* `HELP` lists the supported commands.
* `SETUP` to enter per-port config mode.

For the full configuration menu (including global options) run the configurator from the Linux console or SSH:

```bash
sudo bash /opt/vmodem/bin/vmodem-config.sh
```

The console asks which connected adapter to configure when opening a per-port
submenu; serial `SETUP` always uses the connected port and USB-serial adapter of that session.

Settings load from `/opt/vmodem/etc/defaults.conf`, then optional
`etc/defaults.conf.local`, then `etc/portconfig/`. Script-side fallbacks cover missing
settings. Menu saves write only overrides: global changes to `defaults.conf.local`,
per-port changes to `etc/portconfig/`. Returning a setting to its inherited value
removes the override. Use one configuration session at a time.

```text
System Setup
============

1. Global Wi-Fi settings          (only available via ssh/system console)
2. Global modem defaults          (only available via ssh/system console)
3. Global LCP, PPP & IP defaults  (only available via ssh/system console)
4. Global audio backend           (only available via ssh/system console, on supported Debian 12 platforms)
5. Per-port modem settings
6. Per-port LCP & PPP defaults
0. Exit

Enter your selection:
```

Per-port/per-adapter configurations are stored in `/opt/vmodem/etc/portconfig/` and tied to the **physical USB port** (the udev `ID_PATH`), not the serial adapter itself. You can replace an adapter in the same port and keep its settings. Moving it to another port gives it that port's configuration instead. The `ttyUSB0` / `ttyUSB1` numbering is not used to identify the saved configuration.

Global changes apply after modem instances restart. On exit after saving, the
console offers to restart all running instances, which drops active connections.
You can instead restart later, or unplug and reconnect a specific USB adapter.

### Modem Defaults Configuration

The default serial baud rate is **57600**, and the default modem profile is **V.34bis** (33600/33600 bps). The baud rate controls the serial link between the retro computer and the Raspberry Pi.

Choose the serial baud rate first, then select a modem profile. Only profiles supported by the selected baud rate are shown.

#### Serial Baud Rate vs. Emulated Modem Speed

In V1, the serial baud rate was used to limit the effective connection speed. However, due to the overhead of asynchronous serial communication, the serial baud rate does not directly translate into the achievable data throughput.

For example, assuming 8N1 serial framing (eight data bits, one start bit and one stop bit):

| Serial Baud Rate | Maximum Serial Payload (bps) |
|------------------|------------------------------:|
| 19200 | 15360 |
| 33600 | 26880 |
| 38400 | 30720 |
| 57600 | 46080 |
| 115200 | 92160 |

Consequently, a 33600 baud serial connection cannot provide 33600 bps of payload throughput, and even 57600 baud is insufficient for a 56k modem. Actual PPP payload throughput will be lower still due to protocol overhead.

V2 separates the DTE speed (the serial connection between the computer and the virtual modem) from the emulated modem connection speed. This is achieved by using a higher serial baud rate and applying traffic shaping through the Linux traffic control utility (`tc`) on the PPP interface.

This allows for more accurate emulation of modem connection speeds, including asymmetric downstream and upstream rates, such as those used by V.90 and V.92 modems.

#### Modem Profiles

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
| ISDN | ISDN (single channel by default) | 64000 | 64000 | 115200 |

See [Sound](#sound) for the audio behaviour of the modem profiles.

If either per-port setting changes through serial `SETUP`, the modem saves the configuration and restarts after **10 seconds**.
If you changed the baud rate, remember to change it on your terminal and modem settings as well.

#### ISDN and Channel Bundling

The ISDN modem profile simulates a digital ISDN connection using a single 64 kbit/s B channel by default.

With a DTE speed of 230400 baud, outgoing channel bundling can be enabled to simulate a symmetrical 128 kbit/s connection.

Much like external ISDN terminal adapters with integrated channel bundling capabilities, TPC VModem handles this transparently. The combined bandwidth is simulated over a single PPP session, without actual Multilink PPP negotiation. No Multilink PPP support or configuration is required on the client side.

To enable dual channel operation, simply include `AT&J2` in the modem initialization string of your dialler software.

| Hayes command | Function |
|---|---|
| `AT&J0` | Disable channel bundling (default) |
| `AT&J2` | Enable outgoing channel bundling, requiring at least 230400 baud |
| `AT&J1`, `AT&J3` | Not implemented / not supported |

The current channel bundling setting can be inspected using `AT&V`.
Both `ATZ` and `AT&F` restore the configured reset default.

#### Hybrid Analog and ISDN Operation

I included a little tribute to the legendary ZyXEL Elite 2864I and Omni.Net LCD Plus M, both of which I happened to own back in the day.

Both combined an analog modem with an ISDN terminal adapter in a single device and could be operated in hybrid mode.

| Device | Analog Speeds | ISDN Speeds |
|---|---|---|
| Elite 2864I | 300 bps to 28.8k out of the box (V.21/Bell 103 up to V.34); upgradeable via firmware to 33.6k (V.34bis) and 56k (V.90, 33.6k upload) | Single and Dual Channel, 64k to 128k |
| Omni.Net LCD Plus M | 300 bps to 56k out of the box | Single and Dual Channel, 64k to 128k |

To recreate that particular device experience, Tadditional Hayes commands inspired by ZyXEL's original command set are available.

##### Explicit Dialling Commands

| Hayes command | Function |
|---|---|
| `ATDM<number>` | Modem dial, an alias for `ATD<number>` |
| `ATDI<number>` | ISDN dial, dynamically selects the ISDN profile |

This allows a VModem instance configured with a default analog modem profile, such as V.90, to also operate as an ISDN terminal adapter.

There's one catch though: the DTE speed must be set to at least 115200 baud for this to work. Only then can you use the dynamic ISDN dialling feature, just like on the original ZyXEL modem and TA hybrids.

With a DTE speed of 115200 baud, you are limited to a single 64 kbit/s B channel.

If you also want to make use of the internal channel bundling feature described above, you must set the DTE transmission speed to 230400 baud instead.

##### Default Dialling Mode

Not all communication software allows you to customize the actual dialling command. Windows 95 Dial Up Networking, for example, typically uses `ATDT` for dialling.

To accommodate such applications, ZyXEL introduced the `AT&O` command, allowing the communication mode to be selected independently of the dialling command itself.

TPC VModem implements a subset of these commands:

| Hayes command | Function |
|---|---|
| `AT&O0` | Use the configured modem profile (default) |
| `AT&O1` | Automatic communication mode detection, not implemented/not supported |
| `AT&O2` | Force ISDN dialling, requiring at least 115200 baud |
| `AT&O3` | Dial through the physical analog adapter port, not implemented/not supported |

With `AT&O2` enabled, conventional dialling commands such as `ATD`, `ATDT` and `ATDP` establish an ISDN connection instead of using the configured analog modem profile.

This makes hybrid operation possible even with dialler software that does not support custom dialling commands. Simply include the appropriate `AT&O` command in the modem initialization string.

The communication mode and ISDN channel bundling settings can also be combined:

| Initialization string | Connection mode |
|---|---|
| `AT&O0` | Use the configured modem profile |
| `AT&O2&J0` | ISDN, single B channel (64 kbit/s) |
| `AT&O2&J2` | ISDN, dual B channel (128 kbit/s) |

The last configuration requires a DTE speed of 230400 baud.

For example, a VModem instance configured with a V.90 modem profile and a DTE speed of 230400 baud can be used for both analog modem and single or dual channel ISDN connections, without changing the persistent VModem configuration.

The current dialling mode and channel bundling settings can be inspected using `AT&V`. Both `ATZ` and `AT&F` restore their configured reset defaults.

Once the connection terminates and the VModem instance restarts, the original configured modem profile and Hayes reset defaults are restored.


#### Simulated Line Jitter (Experimental)

Besides limiting the connection speed, TPC-VModem can also simulate
some of the characteristics of an imperfect telephone line by using
the Linux network emulator (`netem`).

The feature is disabled by default and can be enabled globally or
individually for each modem instance through the PPP configuration menu.

The simulation parameters are determined by the actual modem profile
used for the connection:

| Parameter | Analog Modem | ISDN |
|-----------|-------------:|-----:|
| Additional delay per direction | 50 ms | 12 ms |
| Delay variation | 4 ms | 1 ms |
| Delay correlation | 85% | 85% |
| Delay distribution | Normal | Normal |
| Additional average RTT | 100 ms | 24 ms |
| Simulated packet loss | Approx. 0.57% | None |

For now, all analog modem standards share the same simulation parameters,
as do single and dual channel ISDN connections.

Please note that this is an experimental feature and merely an
approximation of real modem line characteristics at the IP layer,
rather than an actual simulation of the physical transmission medium.

### PPP Configuration

Global and per-port menus contain various LCP, PPP and IP-related options below.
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
11. Simulated Line Jitter (experimental) : 0
12. Disable VJ Compression : 0
0. Save and return

Enter your selection:
```

| Setting | What it does |
|---------|--------------|
| Proxy ARP | Enables `pppd` proxy ARP. Usually not needed with NAT. |
| Transparent DNS/HTTP Proxy | Enabled transparent proxying for clients which don't support native proxying. See [Transparent HTTP Proxy](#transparent-http-proxy). |
| PPP Debug | Enables additional `pppd` debugging output. |
| Traffic Statistics | Prints traffic shaping statistics to the journal. |
| Statistics Interval | How often the statistics are printed, in seconds. |
| LCP Echo Interval | Time between PPP LCP echo requests. `0` disables them. |
| LCP Echo Failures | Number of unanswered LCP echoes before the connection is considered lost. |
| Modem Control (DCD) | Uses modem control signals with `pppd`, or local mode when disabled. |
| Subscriber Isolation | Permits or Denies (default) communication between PPP clients. |
| Subscriber LAN Access | Global only. `0` denies access to RFC 1918 networks (default), `1` permits it. `2` is reserved for future custom policies. |
| Simulated Line Jitter (experimental) | Adds artificial packet latencyin each direction to simulate effects of telephone line jitter. `0` disables it (default), `1` enables it. |
| Disable VJ Compression | Disables Van Jacobson TCP/IP header compression with the `pppd` option `novj`. `0` allows normal negotiation (default), `1` disables it. Can be configured globally or per port. |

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

* `vmodem-network.service` manages shared IP forwarding, NAT and the virtual ISP network infrastructure.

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
| 100.64.255.21/32 | FTP server (TCP/21, 20 for active FTP, 50000 to 50099 for passive FTP; HTTP TCP/80) | Provides the public software archive via FTP and HTTP |
| 100.64.255.53/32 | DNS resolver (UDP+TCP/53) | Regular DNS resolution through the system's upstream resolvers, plus local VISP hostname records |
| 100.64.255.153/32 | DNS proxy (UDP+TCP/53) | DNS resolution for transparent HTTP proxying |
| 100.64.255.180/32 | HTTP proxy (TCP/3128 intercepted; explicit port, see below) | Squid forwards HTTP traffic to ProtoWeb parent proxies |
| 100.64.255.80/32 | HTTP server (TCP/80) | Provides the VISP landing web page |

Both DNS services are independent `dnsmasq` instances (`vmodem-dns@dnsresolver` and `vmodem-dns@dnsproxy`), started and stopped together with the `vmodem-network.service` shared network service.
They are mandatory infrastructure: modem instances require both and advertise either `100.64.255.53`, or `100.64.255.153` in transparent proxy mode, to the connected computer as part of the PPP IPCP negotation.
Both instances use the system's configured upstream resolvers and share the local hostname records in `/opt/vmodem/etc/dnsmasq/hosts`.
The local DNS resolver is available to all subscribers, regardless of their transparent proxy setting.

The VISP landing page is served by lighttpd at `http://www.visp.test` (or `http://100.64.255.80/`),
and also supports HTTP/1.0 clients. The web server is managed with the `vmodem-network.service` shared network
service and is installed on all supported platforms. The website files are located in `/opt/vmodem/var/www/`.

Squid is managed by the shared network service and provides both explicit and transparent HTTP proxying. Historical requests outside the direct-access domains are forwarded to ProtoWeb without requiring public DNS resolution for the historical hostname.

The explicit HTTP proxy listens on TCP port 7851.
A local proxy PAC script is provided for automated proxy configuration for browsers supporting this.
It can be accessed when connected via `www.visp.test/proxy.pac` (or `100.64.255.80/proxy.pac`).

#### Public FTP Archive

The public archive is served by vsftpd at `ftp://ftp.visp.test/` and by lighttpd at `http://ftp.visp.test/` (both on `100.64.255.21`). Both are linked from the VISP landing page.

FTP supports anonymous, read only access in both active and passive mode. HTTP access also supports HTTP/1.0 clients.

Both services share `/opt/vmodem/var/ftp/` as their root directory. Place publicly readable files in the `pub/` subdirectory. No third party software is bundled, and the archive is empty by default. vsftpd is managed by `vmodem-network.service`.

#### Transparent HTTP Proxy

Now, what if your browser doesn't support HTTP proxies?

TPC-VModem uses Squid to provide transparent access to [ProtoWeb](https://protoweb.org/), without having to configure a proxy in the browser.

The option is disabled by default. Enable *Transparent DNS/HTTP Proxy* in the PPP configuration menu for the respective modem. On the next dial, the client is offered the DNS proxy at `100.64.255.153`. It returns synthetic address `192.0.2.1` for non-exempt IPv4 names; nftables DNATs their TCP port 80 traffic to Squid at `100.64.255.180:3128`. Local VISP records and names listed in `/opt/vmodem/etc/dnsmasq/exemptions.conf` resolve normally, while HTTP destinations listed in `/opt/vmodem/etc/nftables/proxy_exempt.nft` bypass interception.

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

The lgpio backend is still awaiting hardware validation, particularly audio timing on the Raspberry Pi 1 and first generation Zero models. GPIO controller selection on Raspberry Pi 5 also needs verification; `VMODEM_GPIO_CHIP` can be used to override the controller for troubleshooting.

Both backends provide dial tone, DTMF, ringback, V.34 handshake and PPP line noise based on the recorded data stream. Only one modem can use the audio output at a time; other PPP connections can continue without sound.

ISDN profiles do not generate analog modem audio, regardless of the ATM setting (ATM0 is enforced).

Please note that TPC-VModem does net yet emulate handshakes audio other than V.34.
For now, you'll always hear a V.34 handshake for analog modem profiles.

And yes, the Hayes `ATM*` commands are fully honored.

| Hayes Command | Dial Tone | DTMF | Ringback | Handshake | PPP Line Noise |
|---------------|-----------|------|----------|-----------|----------------|
| `ATM0` | No | No | No | No | No |
| `ATM1` (default) | Yes | Yes | Yes | Yes | 4 seconds (configurable)* |
| `ATM2` | Yes | Yes | Yes | Yes | Continuous* |
| `ATM3` | No | No | Yes | Yes | No |

*Continuous PPP line noise is available only with one active modem and live synthesis. With multiple modems, PPP line noise audio is limited to 2 seconds, even in ATM2 mode.
The original Raspberry Pi 1, Zero and Zero W use a precomputed PPP noise cache for performance reasons, limiting playback to 6 seconds with one modem. The Zero 2 W and Raspberry Pi 2 or newer use live synthesis and can provide continuous PPP audio with one modem.

For testing on the CLI there is also `vmodem-soundctl.sh`, a small shell client for the audio socket. It can play individual effects and test the exclusive audio lease, without establishing a modem connection:

```bash
cd /opt/vmodem/bin
sudo ./vmodem-soundctl.sh dialtone 2
sudo ./vmodem-soundctl.sh dtmf 12345
sudo ./vmodem-soundctl.sh v34
sudo ./vmodem-soundctl.sh acquire
```

#### Audio Backend Selection

On Raspberry Pi OS (Debian 12) installations on Raspberry Pi generations 1 to 4, you can switch between the two audio backends using the `vmodem-config.sh` utility.

To check which audio backend is active, you can invoke `systemctl` as shown:

```bash
systemctl show vmodem-soundd.service -p Id --value
```

Alternatively, use the `/opt/vmodem/bin/vmodem-config.sh` utility.

## Debugging

All TPC-VModem services use a separate journald namespace called `vmodem`.
It's by default limited to 100 MB, to not take up too much disk space on the RPi's SD card.

A compact text-mode dashboard utility is provided, which collects the current service status, network configuration, firewall tables, listening sockets, USB serial devices and recent network service journal entries in one go.

This is propably preferred than running individual systemd commands.

Launch it like so:

```bash
sudo python3 /opt/vmodem/bin/vmodem-status.py
```

Of course, if you really mean to, you can run the systemd commands individually, e.g. `journalctl --namespace=vmodem -fu 'vmodem@ttyUSB0'`.

The services of interest are:

| Service | Systemd Unit |
|---|---|
| Virtual network | vmodem-network.service |
| DNS resolver | vmodem-dns@dnsresolver.service |
| DNS proxy | vmodem-dns@dnsproxy.service |
| HTTP proxy | squid.service |
| Web server | lighttpd.service |
| FTP server | vsftpd.service |
| Sound daemon | vmodem-soundd.service |
| lgpio backend | vmodem-soundd_lgpio.service |
| pigpio backend | vmodem-soundd_pigpio.service |
| pigpiod | pigpiod.service |


## Known Issues

### LSPPP 1.0 (2003)

By default, TPC-VModem uses LCP Echo Requests and LCP Echo Replies to monitor whether the remote PPP client is still online. Together with RTS-based link detection, this provides reliable connection monitoring.

The original LSPPP 1.0, which is included in the GPL releases of Arachne 1.9x, and other projects, has two bugs in its LCP Echo handling:

* Echo Replies contain an incorrect Magic Number.
* Echo Requests remain unanswered while other packet driver applications (e.g. microweb, mTCP, etc) are running.

This has been toroughly investigated in https://github.com/gpdm/TPC-VModem/issues/11
and https://github.com/gpdm/LSPPP/issues/1.

Both issues can cause TPC-VModem to prematurely terminate an otherwise working PPP connection because of the missed out LCP echo replies.

When using the original LSPPP together with TPC-VMode, use the `vmodem-config.sh` utility to disable LCP Echo Timeouts,
either globally, or per-port.

* Set **LCP Echo Timeouts** to `0` (recommended).

Alternatively, replace the original LSPPP 1.0 with my [patched version 1.0.1 of LSPPP](https://github.com/gpdm/LSPPP), which fixes both issues and allows reliable LCP Echo monitoring without changing the default TPC-VModem configuration.


## Acknowledgements

TPC-VModem builds upon the original VMODEM work by Oliver Molini, created between 2020 and 2022.

Thanks also go to Billy Stoughton II and to Hamish for their contributions to the original Steptail VMODEM project,

An additional thanks goes to Sergey Evstegneiev for the implementation of the V.34 modem handshake generator.

## License

The original VMODEM implementation is licensed under the Creative Commons Attribution NonCommercial ShareAlike 4.0 International license.

TPC-VModem is distributed under the same [LICENSE](LICENSE).

## References

* Original [Virtual Modem guide](https://www.steptail.com/guides:virtual_modem)
* Original [Virtual Modem scripts](https://www.steptail.com/guides:virtual_modem:script)
* Original [V.34 handshake generator by serg123e](https://github.com/serg123e/v34handshake)
