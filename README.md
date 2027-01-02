# goscape Helm charts

```bash
helm repo add goscape https://goscape.github.io/helm-charts
helm repo update
helm search repo goscape
```

| Chart | What it installs |
|---|---|
| [`goscape`](charts/goscape/README.md) | The [goscape](https://github.com/goscape/goscape) game server, for any of its game revisions, with its account portal, website and APIs |

The documentation of the server itself is at <https://goscape.github.io/goscape/>.

The admin portal, [goscape-admin](https://github.com/goscape/goscape-admin), has no chart
yet. What it needs of the server is in
[the chart's README](charts/goscape/README.md#the-admin-portal).

## Changing a chart

```bash
make                 # lint, and render the chart every way it promises to work
make snapshots       # after a change that is meant: write anew what the tests compare with
make test-kubernetes # what the chart writes is what Kubernetes takes (Go, the network)
make test-images     # every published server accepts the config the chart writes (Docker)
make test-install    # install it in a cluster made for this, and deleted again (kind)
```

A change to a chart takes a higher `version` in its `Chart.yaml`: that is what releases
it. When such a change reaches `main` and the checks pass, the chart is packed, added to
this repository's [releases](https://github.com/goscape/helm-charts/releases) and listed
in the index on the `gh-pages` branch, which `helm repo add` reads.

One chart serves all game revisions, so it writes only config that all of them know. A
setting that a server has only since a later release needs that release as the chart's
`appVersion`, and a word in the chart's README.

Security problems: see [goscape's policy](https://github.com/goscape/goscape/blob/main/SECURITY.md).
