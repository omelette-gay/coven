# Exposing services to the web over HTTPS

**On the testlab**, HTTPS works, but without real certificates: they come from Vault's CA, which browsers don't trust.
It doesn't run external-dns either, as a wildcard record points every `testlab.omelette.gay` name at the VM.

k3s uses Traefik by default as a reverse proxy through to the different services hosted in our cluster. Traefik on k8s
works by looking at all of the Ingress objects registered in k8s and then creating routing rules to send traffic
to the right service based on this (each ingress usually registers a hostname and a set of paths to route).

To finetune the Traefik configuration for a specific ingress, Traefik will look at the annotations on the Ingress
object in k8s and alter its configuration accordingly. [The list of annotations that can be added to an Ingress is in the Traefik documentation](https://doc.traefik.io/traefik/routing/providers/kubernetes-ingress/).

Traefik redirects all HTTP traffic to HTTPS, so an Ingress doesn't need to do anything for that. Some self-deploying apps
still have a `traefik.ingress.kubernetes.io/router.middlewares: kube-system-redirect-https@kubernetescrd` annotation from
when they did. Remove it when you next change one.

## Which hostnames a namespace can serve

Each namespace can only serve the hostnames in its `omelette.gay/allowed-hostnames` annotation, which Terraform sets
where it creates the namespace. [Admission policies](../tfmodules/admission-policies/) refuse an `Ingress`,
`IngressRoute` or external-dns annotation with any other hostname. In this repo, a service's module fills the annotation
in from the service's hostname. A self-deploying app's hostnames are listed in `coven/apps/` (see [deploying
apps](./deploying-apps.md#hostnames)).

## Access logs

Traefik writes its logs and an access log for every request as JSON on stdout, and Alloy sends them to Loki. Query the
access logs with `{namespace="kube-system", log_type="access"} | json`. Useful fields are `RequestHost` (the site),
`RequestPath`, `ClientHost` (the visitor's IP), `DownstreamStatus`, `RouterName` (which ingress handled it),
`request_User-Agent` and `downstream_Content-Type`. Only the `User-Agent`, `Referer` and `Content-Type` headers are kept,
so cookies and `Authorization` never reach Loki, and query strings are dropped from `RequestPath`.

Requests on port 80 aren't logged, as Traefik redirects them before they reach a site. The HTTPS request that follows is.

Requests that matched a router also get a `host` label (the site, lowercase), so you can select one site cheaply:
`{log_type="access", host="example.org"}`. Requests to hosts we don't serve (mostly scanners) have no `host` label, to
stop each random `Host` header creating a stream.

The **Web traffic** dashboard in Grafana shows visitors, page views, hits and transfer per site, with the most-requested
pages and referring sites. It's a stopgap until proper analytics (#95), and rougher than that: visitors are counted by IP
address, there are no sessions or JavaScript events, and the *Bots* dropdown only filters on user agent.

## Hiding paths from the web

Some services serve their metrics on the same port as everything else, so the metrics are public unless we block them.
Prometheus scrapes them inside the cluster, so it doesn't go through Traefik and isn't affected.

To block a path, add a second router for just that path, with a higher priority than the service's Ingress, that only
allows requests from `127.0.0.1`. Everyone else gets a 403. In this repo, the
[`traefik-block-path`](../tfmodules/traefik-block-path/) module does this. A self-deploying app can do the same in its
own chart with an `IngressRoute` and an `ipAllowList` `Middleware` (see that module's `main.tf`).

Don't use Traefik plugins such as `plugin-blockpath` for this, and Traefik doesn't load any. Traefik downloads plugins
every time it starts, and if the download fails it turns plugins off until the pod restarts, which drops every route
that uses one, so the whole service returns 404 (issue #141).

## Certificates and DNS

Rather than creating and managing certificates ourselves, we can use [cert-manager](https://cert-manager.io/) to do this.
For each certificate we want, we can then instead an annotation to the ingress of `cert-manager.io/cluster-issuer: letsencrypt`
and then configure the `tls` option to specify the secret the cert will be stored in. Cert manager will then request a
certificate and store it in this secret - when Traefik goes and looks at the Ingress definition, it will then read the
certificate from the secret which is managed by cert-manager. Certificates can only be for
[hostnames the namespace can serve](#which-hostnames-a-namespace-can-serve), and only cert-manager can write them.

Finally, we will need to create DNS entries for our services. [external-dns](https://kubernetes-sigs.github.io/external-dns/)
can be used to do this to create entries in Hetzner's DNS manager based on the hostnames specified in the Ingress.
This process should be automatic.
