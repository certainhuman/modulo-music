# Reach it from outside

At home, `http://<your server>:4650` is enough. To listen anywhere else,
put HTTPS in front of the server. Pick one:

- **Cloudflare Tunnel**: no open ports, no certificate to look after. Needs
  a domain on Cloudflare.
- **A reverse proxy** such as Caddy or nginx: needs a domain pointing at
  your home, and ports 80 and 443 open on your router.
- **A VPN** such as Tailscale or WireGuard: only your own devices reach
  it. Nothing to change on the server.

!!! warning "Create your account first"
    Before the server is reachable from the internet, make sure its first
    account exists. Until then, anyone who finds it can claim it.

## Cloudflare Tunnel

`cloudflared` connects out to Cloudflare and passes visits to your
hostname on to Modulo. Run it beside the server, in the same
`compose.yaml`, at a fixed address:

```yaml
services:
  server:
    # ...as before, and:
    environment:
      MODULO_TRUSTED_PROXIES: 172.30.46.10
  cloudflared:
    image: cloudflare/cloudflared:latest
    command: tunnel --no-autoupdate run
    environment:
      TUNNEL_TOKEN: <your tunnel's token>
    restart: unless-stopped
    networks:
      default:
        ipv4_address: 172.30.46.10

networks:
  default:
    ipam:
      config:
        - subnet: 172.30.46.0/24
```

1. In Cloudflare's dashboard, create a tunnel and copy its token.
2. Add a public hostname, such as `music.example.com`, pointing at
   `http://server:4650`.
3. `docker compose up -d`.

`MODULO_TRUSTED_PROXIES` tells Modulo to believe `cloudflared` about who is
visiting, so its limit on wrong passwords applies to each visitor, not to
everyone at once. If Docker says the address range is taken, pick another
free `/24` and change all three addresses.

??? note "`cloudflared` running somewhere else"
    Point the public hostname at `http://<your server>:4650`. To find which
    address its requests come from, sign in once through the hostname with
    a wrong password: the server's log then says `sign-in with a wrong
    username or password address=…`. Put that address in
    `MODULO_TRUSTED_PROXIES`.

## Caddy

[Caddy](https://caddyserver.com) gets and renews a certificate by itself.
For a domain that points at your home, the whole `Caddyfile` is:

```
music.example.com {
	reverse_proxy 127.0.0.1:4650
}
```

## nginx

With a certificate you already have:

```nginx
server {
    listen 443 ssl;
    server_name music.example.com;
    ssl_certificate     /etc/ssl/music.example.com/fullchain.pem;
    ssl_certificate_key /etc/ssl/music.example.com/privkey.pem;
    proxy_read_timeout 120s;

    location / {
        proxy_pass http://127.0.0.1:4650;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

## With a proxy on the same machine

So that nothing reaches Modulo except through the proxy, publish its port on
loopback only, and trust Docker's own network, which the proxy's visits
arrive from:

```yaml
    ports:
      - "127.0.0.1:4650:4650"
    environment:
      MODULO_TRUSTED_PROXIES: 172.16.0.0/12
```

Only trust that range when the port is on loopback only: otherwise anyone
on it could pretend to be someone else.

## Then

- Sign in with `https://music.example.com` in the apps.
- Set **Administration** → **Public address** to `https://music.example.com`
  (or `MODULO_PUBLIC_URL`), so [share links](../use/share-links.md) use it.
- The web app must be at the root of its address: `https://music.example.com/`,
  not `https://example.com/music/`.
