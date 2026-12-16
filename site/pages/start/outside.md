# Access Modulo away from home

[Create the first administrator account](first-sign-in.md) and check that
you can play music on your home network before setting up remote access.

- **Private access** — connect your devices to a VPN such as Tailscale
  or WireGuard. Use the server's VPN address. Anyone opening a share
  link must also be able to reach that address.
- **Public HTTPS address** — use a Cloudflare Tunnel or a reverse proxy.
  This lets people open public share links without joining your VPN.

Serve the web app at the root of a hostname such as
`https://music.example.com/`. A subpath such as `/music/` won't work.
Plain HTTP alone does not encrypt your sign-in.

The examples below use the service name `modulo` from the
[setup guide](server.md#with-docker-compose). If you use the repository's
Compose file, use `server` in the service keys and tunnel address.

## Cloudflare Tunnel

Use a domain on Cloudflare. Create a tunnel and set its public hostname
to route to `http://modulo:4650`. The example runs `cloudflared` beside
Modulo on a dedicated Compose network. It needs no inbound router ports.

Save just the tunnel token in `tunnel-token.txt` beside `compose.yaml`.
Keep it out of version control. Merge the following entries into your
Compose file, keeping the existing image, volumes and other settings.
If you already trust another proxy, add the tunnel address to
`MODULO_TRUSTED_PROXIES` separated by a comma.

```yaml
services:
  modulo:
    environment:
      MODULO_TRUSTED_PROXIES: 172.30.46.10
  cloudflared:
    image: cloudflare/cloudflared:latest
    command: tunnel --no-autoupdate run --token-file /run/secrets/tunnel_token
    secrets:
      - tunnel_token
    restart: unless-stopped
    networks:
      default:
        ipv4_address: 172.30.46.10

secrets:
  tunnel_token:
    file: ./tunnel-token.txt

networks:
  default:
    ipam:
      config:
        - subnet: 172.30.46.0/24
```

If the subnet overlaps an existing network, choose a free subnet and
update both occurrences of the tunnel address. For tunnel-only access,
remove the server's `ports` mapping. Run `docker compose up -d`.

If `cloudflared` runs elsewhere, point it at a server address reachable
from that machine and [identify its proxy address](#verify-the-proxy-address).

## Reverse proxy on the Docker host

Point your domain to your home network. Route HTTPS traffic on port 443
to the proxy and allow port 80 if your certificate setup needs it.
Replace the existing server port mapping with this one so the host
publishes Modulo only on loopback. Run `docker compose up -d`.

```yaml
services:
  modulo:
    ports:
      - "127.0.0.1:4650:4650"
```

### Caddy

[Caddy](https://caddyserver.com) can obtain and renew the certificate.
Use your domain in the `Caddyfile`.

```
music.example.com {
    reverse_proxy 127.0.0.1:4650
}
```

### nginx

Use your hostname and certificate paths. Place the map in the `http`
context. Devices and listen parties need the WebSocket upgrade headers.

```nginx
# In the http context, outside the server block
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 443 ssl;
    server_name music.example.com;
    ssl_certificate     /etc/ssl/music.example.com/fullchain.pem;
    ssl_certificate_key /etc/ssl/music.example.com/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:4650;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 120s;
    }
}
```

## Verify the proxy address

Modulo uses client addresses to limit failed sign-ins. If all requests
appear to come from the proxy, one user's failures can delay everyone.

Before configuring trust, try one incorrect password through the public
address. Find `sign-in with a wrong username or password` in the server log.
Verify that the logged address belongs to the proxy or its Docker gateway.
Set `MODULO_TRUSTED_PROXIES` to that address only if connections from it
come exclusively through a proxy you control. Docker's gateway may differ
from `127.0.0.1`. Avoid trusting an entire private network.

Apply the change, repeat the test and check that the log shows your
client's address.

## Test remote access

1. Turn off Wi-Fi on your phone. Connect to your VPN if you use one.
2. Sign in with the remote address and play a song. Check **Devices**
   with a second client to verify the live connection.
3. For [share links](../use/share-links.md), set **Administration → Public
   address** to the URL recipients can reach. This setting changes the
   URLs Modulo generates. It doesn't configure network access.
4. Open a new link in a signed-out browser. If you use listen parties,
   try a guest link too.
