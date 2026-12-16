# Deploy and Host Fleet on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/fleet-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=fleet-server)

[Fleet](https://github.com/fleetdm/fleet) is open-source device management built on osquery. It shows what runs on your Macs, Windows PCs and Linux servers, answers live SQL queries across them and checks installed software for known vulnerabilities. This template runs Fleet 5.0.0 with private MySQL 8.4 and Redis services.

## About Hosting Fleet

Open the Railway domain and sign in with `ADMIN_EMAIL` and the generated `ADMIN_PASSWORD` from the Fleet service's Variables tab. Set your email before deploying. It defaults to `admin@example.com`. The template creates this admin on a private address before the public port opens, so nobody can claim the setup page. Change the password in Fleet after you sign in. Editing the variables later doesn't change an existing account.

To enroll a device, open **Hosts → Add hosts** in Fleet. The dialog builds a fleetd installer or shows an osquery command with your enroll secret and your Railway address. Agents connect over HTTPS through Railway's edge. No extra ports are needed. `SERVER_URL` sets the initial address. If you connect a custom domain in Networking, update **Settings → Organization settings → Fleet web address** before enrolling devices.

## Common Use Cases

- Keep an inventory of laptops and servers with their hardware, users and software.
- Query every device with SQL, for example to find a vulnerable package version.
- Track policies such as disk encryption, firewall status and OS updates.

## Dependencies for Fleet Hosting

MySQL stores hosts, users, queries and settings on a volume at `/var/lib/mysql`. Redis on its own volume holds live query results and caches. The Fleet service keeps vulnerability feeds, uploaded software installers and osquery result logs on its volume at `/data`. Back up MySQL before upgrades.

### Deployment Dependencies

- [Fleet documentation](https://fleetdm.com/docs)
- [Enroll hosts](https://fleetdm.com/guides/enroll-hosts)
- [Template source](https://github.com/two-workspaces/fleet)

### Implementation Details

The wrapper uses the pinned `fleetdm/fleet:v5.0.0` image. Each start runs `fleet prepare db`, so upgrades apply their migrations before Fleet serves traffic. Fleet then starts on a loopback address. If the database has no users, the wrapper creates the first admin through Fleet's setup API. Then it restarts Fleet on the public port. Upstream registers the setup endpoint only while there are no users, so the public server has no setup route. TLS ends at Railway's edge and Fleet reads the visitor address from `X-Real-IP`. Railway checks `/healthz`, which also tests MySQL and Redis. A setup notice explains missing variables, database or Redis errors and insufficient memory. Fix the setting and redeploy. MySQL runs without binary logs or the performance schema. Its buffer pool is scaled to the service's memory.

**Memory and cost.** Measurements follow after testing.

`FLEET_SERVER_PRIVATE_KEY` encrypts secrets Fleet stores, such as MDM certificates. Keep it unchanged after the first deployment. Fleet allows 10 sign-in attempts per minute across all users. Usage statistics are sent to Fleet by default. Turn them off in **Settings → Advanced options**. Premium features need a Fleet license key in `FLEET_LICENSE_KEY`.

## Why Deploy Fleet on Railway?

Railway provides a public HTTPS endpoint for agents, private networking for MySQL and Redis, and persistent volumes. Run one Fleet replica, since installers are stored on its volume.

This independent community template has no affiliation with Fleet Device Management Inc. Fleet's core is MIT licensed. Code under `ee/` requires a Fleet license. The wrapper is MIT licensed.
