## How everything communicates 

How each app finfds the services that it depends on
| Service | Language | Needs | Host variable | Default host | Port |
|---|---|---|---|---|---|
| vote | Python | Redis | REDIS_HOST | redis | 80 |
| worker | .NET | Redis and PostgreSQL | REDIS_HOST, DB_HOST | redis, db | none |
| result | Node.js | PostgreSQL | PG_HOST | db | 8080 |

This would be the DB name and password of the current 
| Service | User variable | Password variable | Default |
|---|---|---|---|
| worker | DB_USERNAME | DB_PASSWORD | postgres / postgres |
| result | PG_USER | PG_PASSWORD | postgres / postgres |

## Choices taken

The choice taken between the ```/etc/hosts``` vs ```systemd Environment=``` would be the systemd choice since each service gets to keep its own settings in its unit file and it makes it easier for me to see this in git.

## Design decision: three servers

I kept Redis and PostgreSQL together on one data-server because a service is not a server, and one private machine for both data stores keeps the project smaller, cheaper and simpler to deploy and secure. In production I would separate them, because Redis needs memory and PostgreSQL needs disk, and a failure or heavy load on one would not affect the other.

## Firewall rules (one security group per server, rules point at security groups)

- web-server: ports 80 and 8080 from anywhere, port 22 from my IP only (/32).
- data-server: ports 6379 and 5432 only from the web and worker security groups, port 22 only from the web security group (the jump host).
- worker-server: no inbound traffic, except port 22 from the web security group (the jump host).

## Instance sizes

- web-server: t3.micro. vote and result are two small web apps. If it swaps, I resize it.
- data-server: t3.micro. Redis and PostgreSQL are light for a demo with a few votes.
- worker-server: t3.small (or t3.medium if the .NET build runs out of memory). It is the hungriest step of the project.