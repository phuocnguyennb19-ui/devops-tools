# melaio

```bash
docker network create devops-net            # once per host
cp .env.example .env                        # set MELAIO_MASTER_KEY: openssl rand -base64 32
openssl rand -base64 24 | tr -d '\n' > secrets/admin_password && chmod 0444 secrets/admin_password
docker compose up -d
```

The first admin is `MELAIO_ADMIN_EMAIL`. Changing the master key later is not covered here: back it up.
