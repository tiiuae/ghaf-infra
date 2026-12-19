<!--
SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
SPDX-License-Identifier: CC-BY-SA-4.0
-->

# Monitoring

Grafana instance is publicly accessible at <https://monitoring.vedenemo.dev>.
Log in with GitHub. Access requires membership in the `tiiuae` organization
and its `devenv-fi` team.

The hosts in ghaf-infra are monitored with Grafana running on `ghaf-monitoring`.

Hosts opt in to resource metrics with `services.monitoring.metrics.enable`,
which starts `node-exporter`. Enabling `services.monitoring.logs.enable`
starts Grafana Alloy to send systemd journal logs to Loki. Both default to off.

The monitoring server has an additional Hetzner volume attached which stores the
state (metrics and logs) of Grafana, Prometheus & Loki.
Prometheus keeps metrics for 90 days. Loki has no retention period configured,
so it does not expire logs by age.

## Hosts

The nine Prometheus jobs below are configured in
[`hosts/ghaf-monitoring/configuration.nix`](../hosts/ghaf-monitoring/configuration.nix).
Enabling an exporter does not add a host to a scrape job; most target lists
must be updated explicitly.

### Hetzner Cloud

The `hetzner-cloud` job scrapes hosts listed in `hetznerCloudHosts` at their
`internal_ip` on port 9100 over the Hetzner private network, without
authentication.

Alloy on those hosts sends logs to port 3100 on the private IP of
`ghaf-monitoring`. Nginx allows only `POST /loki/api/v1/push` from the
addresses in `hetznerCloudHosts`. Update this list when adding a sender.
This endpoint relies on source IP filtering. The HTTP and gRPC listeners
of Loki itself use loopback on both `ghaf-monitoring` and `ghaf-log`.

The `zot` job scrapes registry metrics from `ghaf-registry` at its
`internal_ip` on port 443, using HTTPS and basic authentication.

### Hetzner Robot

Hetzner robot side machines cannot join the internal network the same way cloud
machines can. For this reason, they are monitored through an ssh proxy
(`sshified`). The scrape job `hetzner-robot` sends its traffic through this
proxy to hosts listed in `hetznerRobotHosts`, on port 9100.

### On-prem

The `office` job scrapes the five Tampere test agents and `nethsm-gateway`
at their `nebula_ip` addresses on port 9100. These hosts must join Nebula
and allow access from the monitoring server.

#### relay-board

The `relay-board` job scrapes `testagent-dev`, `testagent2-prod`, and
`testagent-release` on port 8000 using their `sumu.vedenemo.dev` names.
These agents run `relay_board_exporter.py` to expose relay board status.

#### NetHSM

The `nethsm` job scrapes `nethsm-gateway` and `uae-nethsm-gateway` on port
8000 using their `sumu.vedenemo.dev` names. Each runs `nethsm-exporter`,
which collects metrics from the NetHSM REST API.

`nethsm-gateway-dev` is used by AiC and excluded from Prometheus scraping.
Its configuration still enables exporters. All gateway configurations also
forward NetHSM and systemd logs to Loki.

### UAE

The `uae` job scrapes `uae-azureci-prod` and `uae-nethsm-gateway` at their
`nebula_ip` addresses on port 9100.

The `uae-ssh` job scrapes the UAE builders `uae-azureci-az86-1` and
`uae-azureci-hetzarm-1` and the registry `uae-azureci-registry` through the
same ssh proxy as the [Hetzner Robot](#hetzner-robot) hosts.

The monitoring server cannot reach the UAE lab network, so `uae-testagent-prod`
and `uae-testagent2-prod` [push their metrics](#pushed-metrics).

### Pushed metrics

Hosts with `services.monitoring.metrics.push` are not scraped by Prometheus.
Their Alloy reads `node-exporter` on localhost every 15 seconds and sends the
metrics to the Prometheus remote-write receiver at
`https://monitoring.vedenemo.dev/prometheus/api/v1/write`, with the same
credentials as their logs. The metrics have the label `job="push"`, and
`instance` is the host name.

### Nebula metrics

The `nebula` job includes every host with a `nebula_ip` in `hosts/machines.nix`,
except `nethsm-gateway-dev`.
It scrapes Nebula metrics on port 9101, using `internal_ip` for hosts in
`hetznerCloudHosts` and `nebula_ip` for the rest.

## Alert coverage

Grafana sends alerts to Slack. The
[`up? (Nebula)`](../hosts/ghaf-monitoring/provision/alert-rules/nebula_up.json)
alert fires when Prometheus has failed to scrape a host's Nebula metrics for
two minutes. For ci-release and ci-dbg, that only covers the controllers:
their builders have no Nebula scrape target, and the general
[`up?`](../hosts/ghaf-monitoring/provision/alert-rules/up.json) alert excludes
all three hosts in each environment.

A host that [pushes its metrics](#pushed-metrics) and stops has no failed
scrape to alert on. `up?` also fires for a host whose `push` metrics stopped
arriving within the last 15 days. Silence it when a host stops pushing on
purpose.

The [`earlyoom SIGTERM`](../hosts/ghaf-monitoring/provision/alert-rules/earlyoom.json)
alert looks for low-memory messages in Loki. If its query fails, Grafana raises a
[datasource error](https://grafana.com/docs/grafana/latest/alerting/guides/connectivity-errors/)
alert; if the query returns nothing, the rule stays OK.

The `journal logs missing` alert names expected hosts that have sent no journal
entries to the infrastructure Loki for 30 minutes, including hosts that have
never reported. It evaluates every minute and clears when fresh entries arrive.
The expected list comes from the repository checkout used to build monitoring
and lists the hosts with journal shipping enabled, except `nethsm-gateway-dev`,
as in the scrape configuration. It does not inspect live systems. Updating the
monitoring server retires hosts removed from that list.
Existing five-minute deployment-metrics jobs provide journal activity on idle hosts.
Release and debug hosts are included: silence their alerts for maintenance
lasting longer than 30 minutes. Loki query errors raise separate datasource
alerts. Entries not yet delivered are lost when a
[baseline reset](baseline-reset.md) host reboots.

The scheduled deployment alerts are described in
[scheduled deployment](scheduled-deployment.md#alerts).

## ghaf-log (separate instance)

A second, independent Grafana + Loki instance runs on `ghaf-log`
(<https://ghaflogs.vedenemo.dev>). It handles Ghaf device logs separately from the
infrastructure monitoring on `ghaf-monitoring`.

| URL | Purpose |
|---|---|
| <https://ghaflogs.vedenemo.dev> | Grafana UI with GitHub login (`tiiuae` org, `devenv-fi` and `phone` teams) |
| <https://loki.ghaflogs.vedenemo.dev> | Loki API with split basic authentication (push-only vs. read-only queries) |

External log producers (e.g. Ghaf devices running Alloy or promtail) push logs
to `POST /loki/api/v1/push` using `loki_basic_auth` in
`hosts/ghaf-log/secrets.yaml`. Read-only Loki query endpoints
(`/loki/api/v1/query*`, `/labels`, `/label/*/values`, `/series`, `/index/stats`,
`/tail`) require the separate `loki_query_basic_auth` credential, which is
provisioned to Finland and UAE HW testagents as `/run/secrets/loki-query-login`
and `/run/secrets/loki-query-pass`. All other paths (`/config`, `/metrics`,
`/ready`, etc.) return `404`.

Like `ghaf-monitoring`, state is stored on a Hetzner volume under `/data/`.

## Development

A lot of the monitoring config depends on the host data in `hosts/machines.nix`
to be present.

To debug Prometheus jobs directly, port-forward the loopback listener over SSH
(`ssh -L 9090:127.0.0.1:9090 <ghaf-monitoring>`) and open
<http://127.0.0.1:9090/prometheus>. Public `/prometheus` access on
`monitoring.vedenemo.dev` is restricted to `POST /prometheus/api/v1/write`.

Everything in Grafana is provisioned through the Nix configuration, with JSON
definitions under `provision/`. Only the Deployments dashboard can be saved
from the Grafana UI. Unsaved edits only affect your own view; saved edits
apply to all users until the provisioned JSON changes. To change other items,
duplicate the item, make your changes, test it and export the JSON.

Some items can be exported with the option
`Export the dashboard to use in another instance`, which should be used when
it's available.
