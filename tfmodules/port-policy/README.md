# Port policy

A ValidatingAdmissionPolicy that only lets a namespace publish the ports it's been given. It applies to every namespace,
so one with no list can't publish any. Called by the bootstrap stack.

The list is the `omelette.gay/allowed-ports` annotation on the `Namespace`, such as `80/TCP,443/TCP`. Terraform sets it
where it creates the namespace: the game servers' modules fill it in from their own port, and self-deploying apps' come
from `allowed_ports` in [app-namespace](../app-namespace/). Apps can't edit their own `Namespace`, so they can't change
it.

- **`LoadBalancer`** Services can only use ports on the list. k3s opens these on the node itself.
- **`NodePort`** Services are refused. `LoadBalancer` Services still get NodePorts automatically, and Traefik needs its
  ones, but [the firewall](../../roles/omelette.firewall/) refuses them from outside.
- **`externalIPs`** are refused.

It checks changes to a Service's `spec`, not what's already there: taking a port off a list doesn't close it.

The port also has to be [open in the firewall](../../roles/omelette.firewall/README.md#opening-a-port).
