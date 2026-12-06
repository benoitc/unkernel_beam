# Use the network

This page shows you how to give the guest a network. You need it when a
program in the guest fetches something: a package for `apk` or `apt`, a
file over HTTP, an API.

The guest runs Linux's own TCP/IP stack over an Ethernet device. The host
is everything at the other end of the wire: it answers the guest's ARP,
DHCP and DNS, and carries each TCP connection and UDP flow over a socket
of the Erlang node, as the SDK's `directBackend()` does in Node.

## Turn it on

```erlang
{ok, Vm} = unkernel_beam:boot(#{net => true}),
{ok, #{stdout := Page}} =
    unkernel_beam:exec(Vm, "wget", ["-q", "-O-", "http://example.com/"]).
```

```sh
make run NET=1
```

The network is off unless you ask for it.

## Install packages

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine, net => true, data => "data.img"}),
{ok, #{exit_code := 0}} =
    unkernel_beam:exec(Vm, "apk", ["add", "curl"],
                       #{user => 0, timeout => timer:minutes(15)}).
```

With a data disk the packages are still there at the next boot. An
`apk update` and an `apk add` took under four minutes together on an
Apple M4 Pro under heavy load: the downloads are quick, and the guest's
work on them is aarch64 code the kernel emulates.

## Fetch over HTTPS

```sh
apk add curl ca-certificates
curl --cacert /etc/ssl/certs/ca-cert-GTS_Root_R1.pem https://google.com
```

Name the one root certificate the site needs when a server hangs up on
you. A TLS handshake is aarch64 code the kernel emulates: with curl's
defaults it takes about 12 s on an Apple M4 Pro, 7 s of which is curl
reading every certificate of the CA bundle. A server that allows a
handshake less time than that closes the connection, and curl reports
`(55) Send failure: Broken pipe` or an unexpected end of file. Google's
servers allow 10 s. With one root the handshake takes about 5 s.

`ca-certificates` puts each root in a file of its own under
`/etc/ssl/certs`. A server with a longer limit, such as `example.com` at
more than 13 s, answers without `--cacert`. `curl -k` is faster still and
checks nothing: keep it for a test.

## Reach the host

```erlang
{ok, Vm} = unkernel_beam:boot(#{net => #{host_loopback => true}}).
```

The gateway's address, `10.0.2.2`, then stands for the host's `127.0.0.1`:
a server listening there on port 8080 answers `http://10.0.2.2:8080/` in
the guest.

## Notes

- The guest is `10.0.2.15/24`, the gateway `10.0.2.2` and the DNS server
  `10.0.2.3`, as the SDK has them.
- The guest reaches what the node reaches, with the node's rights: there is
  no filter between them.
- DNS asks the host's resolver for IPv4 addresses. There is no IPv6.
- A ping to the gateway or the DNS server is answered; any other gets
  "administratively prohibited".
- Nothing comes in that the guest did not start. To reach a server in the
  guest, use `connect/2` over vsock ([Talk over vsock](vsock.md)).
- A download from the host's loopback runs at about 2 MB/s on an M4 Pro.
- With the network on, the guest's terminal server, which `exec/3` uses,
  starts once DHCP has given the guest its address.
