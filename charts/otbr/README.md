# otbr

![Version: 26.12.0](https://img.shields.io/badge/Version-26.12.0-informational?style=flat-square) ![AppVersion: v2026.12.0](https://img.shields.io/badge/AppVersion-v2026.12.0-informational?style=flat-square)

OpenThread Border Router (OTBR) connects a Thread network to the host infrastructure network

**This chart is not maintained by the upstream project and any issues with the chart should be raised [here](https://github.com/retsamedoc/helm-charts/issues/new/choose)**

## Source Code

* <https://github.com/openthread/ot-br-posix>

## Requirements

Kubernetes: `>=1.31.0-0`

## Dependencies

| Repository | Name | Version |
|------------|------|---------|
| file://../common | common | 26.9.0 |

## TL;DR

```console
helm repo add retsamedoc https://retsamedoc.github.io/helm-charts/
helm repo update
helm install otbr retsamedoc/otbr
```

## Installing the Chart

To install the chart with the release name `otbr`

```console
helm install otbr retsamedoc/otbr
```

## Uninstalling the Chart

To uninstall the `otbr` deployment

```console
helm uninstall otbr
```

The command removes all the Kubernetes components associated with the chart **including persistent volumes** and deletes the release.

## Configuration

Read through the [values.yaml](./values.yaml) file. It has several commented out suggested values.
Other values may be used from the [values.yaml](https://github.com/retsamedoc/helm-charts/tree/main/charts/common/values.yaml) from the [common library](https://github.com/retsamedoc/helm-charts/tree/main/charts/common).

Specify each parameter using the `--set key=value[,key=value]` argument to `helm install`.

```console
helm install otbr \
  --set env.TZ="America/New York" \
    retsamedoc/otbr
```

Alternatively, a YAML file that specifies the values for the above parameters can be provided while installing the chart.

```console
helm install otbr retsamedoc/otbr -f values.yaml
```

## Custom configuration

A default `helm install` renders a Deployment with no radio and `hostNetwork: false`, so it will **not** form a Thread network.

OTBR creates a TUN interface (`wpan0`) and exchanges mDNS and IPv6 router advertisements with the LAN that Matter controllers and devices use. An ordinary pod network, Service or Ingress cannot carry that traffic. Attach the pod to that LAN with **Multus** or **hostNetwork**.

### Quick start with Multus on a VLAN

```yaml
otbr:
  radio:
    device: /dev/ttyUSB0
    baudRate: 460800
    flowControl: true

multus:
  enabled: true
  createNetworkAttachmentDefinition: true
  master: eth0   # NIC on the node whose switch port carries the VLAN tagged
  vlanId: 7      # omit if that NIC is already on the right network

controllers:
  main:
    pod:
      nodeSelector:
        kubernetes.io/hostname: <node-with-radio>
```

Setting `otbr.radio.device` turns on the automatic setup:

- mounts the radio at `/dev/ttyRCP` and `/dev/net/tun` in the container
- sets `OT_RCP_DEVICE` and `OT_INFRA_IF`
- runs OTBR privileged with `NET_ADMIN` and `NET_RAW`, unless you set your own `securityContext`
- applies the forwarding and router advertisement sysctls in an init container
- enables `persistence.data`
- opens the REST API on all interfaces (`OT_REST_LISTEN_ADDR=0.0.0.0`)

The namespace must allow privileged pods and `hostPath` volumes. Multus must already be installed in the cluster; see the [k3s Multus guide](https://docs.k3s.io/networking/multus-ipams).

Rancher shows the main settings from `questions.yaml`. Use the YAML editor for the rest, including `multus.routes`.

### Home Assistant

Add the **OpenThread Border Router** integration with the URL of the **REST API on port 8081**:

| Setup | URL |
| --- | --- |
| Multus, Home Assistant in the same cluster | `http://<release>.<namespace>.svc.cluster.local:8081` |
| hostNetwork | `http://<node-ip>:8081` |

Port 8080 is only the web UI. Pointing the integration there, or at anything else that answers `404` for `/node/ba-id`, produces `The OTBR does not support Border Agent ID`. Check the endpoint with:

```bash
curl -sS http://<host>:8081/node/ba-id
curl -sS http://<host>:8081/.well-known/thread/br-rest
```

The image itself binds REST to `127.0.0.1`. The automatic setup changes that. If you configure the chart manually, set `OT_REST_LISTEN_ADDR=0.0.0.0` whenever Home Assistant runs in another pod or on another host.

Neither the REST API nor the web UI has authentication, and REST reveals the Thread network key. With Multus, port 8081 is also reachable from the attached LAN. Set `otbr.exposeRestApi: false` if you do not need remote access. The web UI stays on loopback unless `otbr.exposeWebUi: true`. Its topology view calls port 8081 on the same hostname from your browser.

For discovery and Matter traffic, Home Assistant and the Matter server need access to the same LAN or VLAN as the OTBR backbone. The URL above only manages OTBR.

### Radio coprocessor

`baudRate` and `flowControl` must match the radio firmware. The default of 1000000 follows the official image; many radios built with OpenThread's default use 460800. A mismatch shows up as repeated RCP or spinel timeouts in the logs. Prefer a `/dev/serial/by-id/...` path so the name survives reboots. Pin the pod to the node that has the radio.

To pass other radio parameters, set `OT_RCP_DEVICE` yourself and use `/dev/ttyRCP` as the path. Environment variables you set always take precedence.

### Multus

`eth0` remains on the cluster CNI and serves REST and the web UI. The secondary interface (`net1` by default) is the OTBR backbone and carries router advertisements, mDNS and forwarded IPv6. OTBR uses one backbone, so choose the single network where your Matter controllers live.

The chart sets `k8s.v1.cni.cncf.io/networks: [namespace/]name@interface`. To reuse an existing NetworkAttachmentDefinition, set only `enabled`, `name` and, if needed, `namespace`:

```yaml
multus:
  enabled: true
  name: <existing-network>
  namespace: kube-system
```

Reuse a `macvlan` or `ipvlan` (l2) network that does not take over the IPv4 default route on `eth0`. DHCP-based networks often do when the lease includes a router.

#### Addresses and routes

Leave `multus.ipam.addresses` empty in most cases. OTBR works over link-local IPv6, advertises the route to the Thread prefix on its own, and the pod learns addresses and routes from router advertisements on the LAN. NAT64 traffic from Thread devices leaves through the default route on `eth0`. Add a static IPv4 address if you also want mDNS over IPv4.

Use `multus.routes` for routes that are not advertised. They apply to created and existing networks:

```yaml
multus:
  ipam:
    addresses: ["fd00:7::10/64"]
  routes:
    - {dst: "fd00:20::/64", gw: "fe80::1"}
```

An IPv6 default route (`::/0`) gets metric 2048, so any default route from the cluster CNI keeps priority. An IPv4 default route is rejected.

#### VLANs

With `multus.vlanId`, the chart generates a `macvlan` network on top of `<master>.<id>` on the node. A small DaemonSet named `<release>-vlan` creates that interface and brings it back after a reboot. Other pods on the same node, such as a Matter server, can share it through their own NetworkAttachmentDefinition.

- The switch port must carry the VLAN tagged. Allow multicast on it.
- The DaemonSet runs with `hostNetwork` and `NET_ADMIN`, follows the pod's `nodeSelector`, required node affinity and `tolerations`, and skips nodes that lack `multus.master`.
- A new interface gets no IPv6 address on the node. It is left in place on uninstall.
- If the node already has that VLAN under another name, set `multus.master` to that name and leave `multus.vlanId` at 0.
- The OTBR pod can wait briefly in `ContainerCreating` while the interface is created.

### hostNetwork

```yaml
otbr:
  radio:
    device: /dev/ttyACM0
  infrastructureInterface: eth0
controllers:
  main:
    pod:
      hostNetwork: true
      nodeSelector:
        kubernetes.io/hostname: <node-with-radio>
```

This matches the official Docker setup. OTBR changes sysctls and firewall rules on the node, and REST is reachable on every interface of the node. For a VLAN, pass an existing host interface such as `eth0.7`. Avoid a LoadBalancer Service here, because k3s ServiceLB would claim the same host ports.

With Multus or hostNetwork, Service and Ingress carry only HTTP for the web UI and REST API.

### Persistence

The entrypoint stores the Thread dataset in `/data/thread`. Without a volume at **`/data`**, a restart loses the dataset. Tune size and class under `persistence.data`, add `retain: true` to keep it after uninstall, or set `otbr.persistData: false` for disposable storage.

### Sysctls

The init container `prepare-network` applies the settings from upstream's `etc/docker/border-router/setup-host`:

- `net.ipv4.ip_forward = 1`
- `net.ipv6.conf.all.forwarding = 1`
- `net.ipv6.conf.<backbone>.accept_ra = 2`
- `net.ipv6.conf.<backbone>.accept_ra_rt_info_max_plen = 64`

With Multus these affect only the pod, and IPv6 is also switched on for the backbone interface. The last setting needs a kernel built with `CONFIG_IPV6_ROUTE_INFO`; the init container warns and continues without it. Set `otbr.configureSysctls: false` if you manage these settings elsewhere.

### Manual configuration

If `otbr.radio.device` is empty and `multus.enabled` is false, the chart adds nothing automatically, so configurations written for earlier versions keep working. In that mode provide the devices under `persistence.rcp` and `persistence.tun`, storage under `persistence.data`, a `securityContext`, `OT_RCP_DEVICE`, `OT_INFRA_IF`, `OT_REST_LISTEN_ADDR`, and the sysctls above. The image reads `OT_INFRA_IF`; it ignores `BACKBONE_INTERFACE` and `RADIO_URL` used by other images.

### Troubleshooting

| Symptom | Check |
| --- | --- |
| Home Assistant reports no Border Agent ID support | The URL uses port 8081 and `GET /node/ba-id` returns a JSON string. |
| Cannot connect from Home Assistant | `OT_REST_LISTEN_ADDR=0.0.0.0` is set. |
| Pod stuck in `ContainerCreating` | `kubectl describe pod`, `kubectl logs ds/<release>-vlan`, and that the CNI plugins exist. |
| `Backbone interface net1 not found` | Multus is the active CNI on that node. |
| otbr-agent exits repeatedly | Baud rate, flow control and the device path. |
| No mDNS or routes on the LAN | Tagged VLAN on the switch, multicast filtering, and `ip -6 route` inside the pod. |

## Values

**Important**: When deploying an application Helm chart you can add more values from the common library chart [here](https://github.com/retsamedoc/helm-charts/tree/main/charts/common)

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| controllers.main.containers.main.env | object | See below | environment variables. |
| controllers.main.containers.main.env.TZ | string | `"UTC"` | Set the container timezone |
| controllers.main.containers.main.image.pullPolicy | string | `"IfNotPresent"` | image pull policy |
| controllers.main.containers.main.image.repository | string | `"openthread/border-router"` | image repository |
| controllers.main.containers.main.image.tag | string | `"v2026.12.0"` | image tag |
| controllers.main.pod.hostNetwork | bool | `false` | Use the node network namespace. The alternative to `multus`; the two cannot be combined. Default false so the chart renders without a radio. |
| controllers.main.pod.nodeSelector | object | {} | Labels of the node that has the radio, e.g. `kubernetes.io/hostname: <node>`. |
| controllers.main.strategy | string | `"Recreate"` |  |
| multus.cniVersion | string | `"1.0.0"` | CNI spec version written to the generated config. |
| multus.createNetworkAttachmentDefinition | bool | `false` | Create the NetworkAttachmentDefinition. Leave false to use an existing one. The settings below are only read when this is true. |
| multus.enabled | bool | `false` | Attach a secondary Multus interface and use it as the OTBR backbone. Requires Multus in the cluster. |
| multus.interface | string | `"net1"` | Name of the secondary interface inside the pod. Max 15 characters. |
| multus.ipam.addresses | list | [] | Optional static IPv4 or IPv6 addresses with prefix length, e.g. `<address>/<prefix>`. Empty is enough: OTBR uses link-local IPv6 and learns addresses from router advertisements. |
| multus.master | string | `""` | Parent interface on the node, e.g. `eth0`. Required when creating the NAD. |
| multus.mode | string | `""` | Plugin mode. Empty uses `bridge` for macvlan and `l2` for ipvlan. |
| multus.name | string | `""` | Name of the NetworkAttachmentDefinition. Required for an existing one. Empty when creating one uses `<release full name>-lan`. |
| multus.namespace | string | `""` | Namespace of the NetworkAttachmentDefinition. Empty uses the release namespace. |
| multus.routes | list | [] | Extra routes through the secondary interface, for created and existing networks: `- {dst: <cidr>, gw: <gateway>}`. `gw` is optional. OTBR advertises the Thread prefix itself, and router advertisements are learned automatically. |
| multus.type | string | `"macvlan"` | Plugin for the generated network: macvlan or ipvlan. |
| multus.vlanId | int | `0` | 802.1Q VLAN ID (1-4094) to tag on multus.master. 0 uses multus.master as it is. The chart creates a shared `<master>.<id>` interface on the node with a small DaemonSet. |
| otbr.configureSysctls | bool | `true` | Apply the upstream forwarding and router advertisement sysctls in a privileged init container. With hostNetwork these change the node's settings. |
| otbr.exposeRestApi | bool | `true` | Listen for REST API connections on all interfaces so Home Assistant can reach port 8081. The API has no authentication and exposes the Thread network key. |
| otbr.exposeWebUi | bool | `false` | Listen for web UI connections on all interfaces. The UI has no authentication. When false it is reachable through port-forward. |
| otbr.infrastructureInterface | string | `""` | Backbone interface inside the pod or host. With Multus this defaults to multus.interface. Required with hostNetwork, e.g. `eth0`. |
| otbr.persistData | bool | `true` | Enable persistence.data to keep the Thread dataset across restarts. |
| otbr.radio.baudRate | int | `1000000` | UART baud rate. Must match the radio firmware; 460800 and 1000000 are common. |
| otbr.radio.device | string | `""` | Serial device of the radio coprocessor on the node, e.g. `/dev/ttyUSB0` or a stable `/dev/serial/by-id/...` path. |
| otbr.radio.flowControl | bool | `false` | Enable hardware (RTS/CTS) flow control. Must match the radio firmware. |
| persistence | object | See values.yaml | Configure persistence settings for the chart under this key. |
| service | object | See values.yaml | Configures service settings for the chart. Carries only the web UI and REST API. With Multus, Home Assistant in the cluster connects to port 8081 of this Service. |

## Support

- Open an [issue](https://github.com/retsamedoc/helm-charts/issues/new/choose)

----------------------------------------------
Autogenerated from chart metadata using [helm-docs v1.14.2](https://github.com/norwoodj/helm-docs/releases/v1.14.2)
