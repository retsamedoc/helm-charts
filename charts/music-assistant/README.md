# music-assistant

![Version: 26.12.0](https://img.shields.io/badge/Version-26.12.0-informational?style=flat-square) ![AppVersion: 2.11.3](https://img.shields.io/badge/AppVersion-2.11.3-informational?style=flat-square)

Music Assistant server for a unified library and speakers across streaming services and local players

**This chart is not maintained by the upstream project and any issues with the chart should be raised [here](https://github.com/retsamedoc/helm-charts/issues/new/choose)**

## Source Code

* <https://github.com/music-assistant/server>
* <https://www.music-assistant.io>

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
helm install music-assistant retsamedoc/music-assistant
```

## Installing the Chart

To install the chart with the release name `music-assistant`

```console
helm install music-assistant retsamedoc/music-assistant
```

## Uninstalling the Chart

To uninstall the `music-assistant` deployment

```console
helm uninstall music-assistant
```

The command removes all the Kubernetes components associated with the chart **including persistent volumes** and deletes the release.

## Configuration

Read through the [values.yaml](./values.yaml) file. It has several commented out suggested values.
Other values may be used from the [values.yaml](https://github.com/retsamedoc/helm-charts/tree/main/charts/common/values.yaml) from the [common library](https://github.com/retsamedoc/helm-charts/tree/main/charts/common).

Specify each parameter using the `--set key=value[,key=value]` argument to `helm install`.

```console
helm install music-assistant \
  --set env.TZ="America/New York" \
    retsamedoc/music-assistant
```

Alternatively, a YAML file that specifies the values for the above parameters can be provided while installing the chart.

```console
helm install music-assistant retsamedoc/music-assistant -f values.yaml
```

## Custom configuration

This chart runs the official `ghcr.io/music-assistant/server` image on k3s. Music Assistant [officially supports](https://www.music-assistant.io/installation/) only the Home Assistant App and standalone Docker, and upstream may ask you to reproduce problems there.

### Architecture

With Multus enabled the pod has two interfaces and `hostNetwork` stays off:

| Interface | Network | Used for |
| --- | --- | --- |
| `eth0` | Cluster CNI (Flannel on k3s) | ClusterIP Service, Traefik Ingress, probes, DNS, internet access over the default route |
| `net1` | macvlan on the speakers' VLAN | mDNS/SSDP discovery and direct audio traffic with speakers |

Values in `<angle brackets>` below are placeholders. The chart has no default for the node label, VLAN interface, address, subnet or gateway.

### What the chart manages

| Managed by this chart | Provided outside this chart |
| --- | --- |
| Deployment, ServiceAccount, probes | Multus and its `NetworkAttachmentDefinition` CRD |
| ClusterIP Service | `macvlan` and `static` CNI binaries on the node |
| `/data` PVC (optional) | Node label, StorageClass and volumes |
| Ingress or HTTPRoute (optional) | Traefik, Gateway, TLS secrets, DNS |
| Multus pod annotation | Existing NetworkAttachmentDefinition |
| NetworkAttachmentDefinition (only when enabled) | VLAN interface, switch config, DHCP exclusion, firewall |

### Prerequisites

#### Multus

Install Multus following the [k3s Multus guide](https://docs.k3s.io/networking/multus-ipams). Flannel remains the primary CNI. On a standard k3s install the CNI config lives in `/var/lib/rancher/k3s/agent/etc/cni/net.d` and the binaries in `/var/lib/rancher/k3s/data/cni`. Check that the CRD and the Multus pods exist:

```bash
kubectl get crd network-attachment-definitions.k8s.cni.cncf.io
kubectl -n kube-system get pods -o wide | grep multus
```

#### CNI plugins

The node must have the [`macvlan`](https://www.cni.dev/plugins/current/main/macvlan/) and [`static`](https://www.cni.dev/plugins/current/ipam/static/) plugins from [containernetworking/plugins](https://github.com/containernetworking/plugins) in the directory Multus searches. An existing NetworkAttachmentDefinition that uses another IPAM plugin needs that plugin instead.

```bash
ls -l /var/lib/rancher/k3s/data/cni/{macvlan,static}
```

NixOS manages k3s declaratively, so confirm the bin directory and config directory that your NixOS setup and Multus install actually use, and add missing plugins through that configuration.

#### Node label

Label the node that owns the VLAN interface, then use the same key and value in `nodeSelector`. `kubernetes.io/hostname` also works.

```bash
kubectl label node <node> <label-key>=<label-value>
```

Add `tolerations` if the node is tainted and `affinity` for further placement rules.

#### VLAN and switching

- The host creates the VLAN subinterface (for example `<nic>.7` for VLAN 7) and that subinterface is `multus.master`. The chart does not tag frames itself.
- The switch port for the physical NIC must carry that VLAN tagged. Use a trunk or hybrid port that allows the VLAN ID, and keep the node's management VLAN configured as before.
- Speakers need access to the same VLAN, through untagged access ports or a Wi-Fi SSID mapped to it.
- Disable client isolation and multicast filtering on that SSID or port. If IGMP snooping is on, make sure the VLAN has an IGMP querier.
- `macvlan` gives the pod its own MAC address. Port security limits on MAC count will block it.

#### Static address

Pick an IPv4 address in the VLAN subnet and keep the DHCP server from handing it out. The simplest way is an address outside the DHCP pool or inside an exclusion range. An ordinary DHCP reservation is tied to a MAC address, and macvlan generates a new MAC for each pod, so do not rely on one. The subnet must not overlap the k3s pod or Service CIDRs.

### Configuration

Create a NetworkAttachmentDefinition with the chart:

```yaml
controllers:
  main:
    pod:
      nodeSelector:
        <label-key>: "<label-value>"

multus:
  enabled: true
  name: iot-vlan7
  createNetworkAttachmentDefinition: true
  master: <nic>.7
  mode: bridge
  ipam:
    address: <static-ip>/<prefix>
```

This sets the pod annotation `k8s.v1.cni.cncf.io/networks: iot-vlan7@net1`. With `multus.namespace` set it becomes `<namespace>/iot-vlan7@net1`; Multus can be configured to refuse attachments from other namespaces. Changing the generated CNI config restarts the pod.

The generated config contains only the address, so traffic to the VLAN subnet uses `net1` and everything else uses `eth0`:

```json
{
  "cniVersion": "0.3.1",
  "name": "iot-vlan7",
  "type": "macvlan",
  "master": "<nic>.7",
  "mode": "bridge",
  "ipam": { "type": "static", "addresses": [ { "address": "<static-ip>/<prefix>" } ] }
}
```

`multus.ipam.gateway` is written into that entry, but the static plugin creates routes only from `multus.ipam.routes`. Leave the gateway empty unless you need it. Never add a default route here, because it conflicts with the one on `eth0`.

To reuse an existing NetworkAttachmentDefinition, leave `createNetworkAttachmentDefinition: false` and set only `name` and, if needed, `namespace`. That definition must assign one fixed address and must not replace the default route.

Set `multus.enabled: false` to run with `eth0` only. In that mode the chart keeps `hostNetwork` available for other setups, but it cannot be combined with Multus.

Rancher shows the main settings from `questions.yaml`. Use the YAML editor for the rest.

#### One instance

A static address and the `/data` volume belong to a single pod. While Multus is enabled, the chart rejects `replicas` above 1, autoscaling, controller types other than `deployment`, and strategies other than `Recreate`. The `static` IPAM plugin does not track allocations, so do not scale the Deployment by hand and do not attach another workload to a definition that uses the same address. Upgrades have brief downtime while the pod is replaced.

### First-run network settings

Music Assistant chooses the address of the default route, which is `eth0`, and has no environment variable to change that. After creating the admin account, open **Settings → System → Network**:

1. Under **Local network**, turn off Automatic and set **Internal URL** to `http://<static-ip>:8095`.
2. Enable **Show advanced settings**. Under **Audio streaming**, set **Published IP address** to `<static-ip>`.
3. Leave **Bind to IP/interface** at `0.0.0.0` for both servers. Binding only to the static address breaks the Service, Ingress and probes.

These settings are stored in `/data`. Restart the pod afterwards so every provider picks them up.

### Access

**Web UI.** Use port-forward, or enable `ingress.main` with a hostname. Ingress goes to the `http` Service port (8095) and passes the WebSocket connection the UI needs. Serve it from the root path. Set up the admin account before exposing the UI, and keep it off the public internet.

```yaml
ingress:
  main:
    enabled: true
    annotations:
      cert-manager.io/cluster-issuer: <issuer>
    hosts:
      - host: <hostname>
        paths:
          - path: /
            pathType: Prefix
            service:
              identifier: main
              port: http
    tls:
      - hosts: [<hostname>]
        secretName: <tls-secret>
```

`route.main` offers a Gateway API HTTPRoute on clusters that have the CRDs and a Gateway. TLS for it is configured on the Gateway.

**Speakers.** They discover Music Assistant over `net1` and open connections straight to `<static-ip>`. Nothing is exposed with hostPort or NodePort. Typical ports are 8097 for streams, 8095 for artwork and the API, 5353/udp for mDNS, 1900/udp for SSDP and 39831 for AirPlay remote control. That list is incomplete: protocols such as AirPlay also open dynamic TCP and UDP ports. Ingress and HTTPRoute carry none of this speaker traffic.

Any firewall on the VLAN or host, and any isolation between Wi-Fi and wired clients, must allow direct two-way traffic between speakers and `<static-ip>`, including dynamic ports. The chart creates no firewall rules and no NetworkPolicy. Flannel NetworkPolicies apply to `eth0`; add them only if they keep the Service and probes reachable.

**Home Assistant.** Add the Music Assistant integration manually if it is not discovered.

- Inside the cluster: `http://<service>.<namespace>.svc.cluster.local:8095`. The Service is normally named after the release.
- Outside the cluster on the same VLAN: `http://<static-ip>:8095`.
- Outside the cluster elsewhere: the Ingress URL.

Home Assistant entities used by Music Assistant go the other way. Connect it under **Settings → System → Home Assistant**, using a URL reachable from `eth0`, or over `net1` when Home Assistant is in that subnet.

If Home Assistant runs on the same host as the pod, it cannot reach `<static-ip>`, because a macvlan child and its parent interface do not talk to each other. Use the Service or Ingress, or add a macvlan shim interface on the host.

### Storage and resources

- `/data` holds settings, the library and the cache. `retain: true` keeps the PVC after uninstall or when persistence is turned off. The PVC name stays fixed even if more PVCs are added. Delete a retained PVC yourself when the data is no longer needed.
- An empty `storageClass` uses the cluster default. Access mode and StorageClass cannot be changed on an existing PVC.
- `existingDataClaim` mounts an existing PVC, including one retained from an earlier release.
- With node-local storage, the volume's node and `nodeSelector` must agree.
- Mount music read-only under `/media`, through an existing PVC or NFS, as shown in `values.yaml`. The chart grants no extra privileges. Mounting shares from inside Music Assistant would need `SYS_ADMIN`, `DAC_READ_SEARCH` and unconfined AppArmor, so avoid it.
- The chart keeps the image's default user and adds no capabilities. AirPlay 2 synchronization relies on UDP ports 319 and 320, so retest speaker grouping if you switch to a non-root user.
- Upstream asks for at least 2 GB of RAM and recommends 4 GB or more, which Smart Fades also need. Consider a 4Gi limit and leave CPU unlimited.
- Do not reuse `/data` between stable and beta releases.
- The startup probe allows 10 minutes. If you change the web port in Music Assistant, update the probes and `service.main.ports.http`.

### Verify the interfaces

```bash
NS=<namespace>; REL=<release>
POD=$(kubectl -n $NS get pod -l app.kubernetes.io/instance=$REL -o jsonpath='{.items[0].metadata.name}')
kubectl -n $NS get pod $POD -o wide
kubectl -n $NS get pod $POD -o jsonpath='{.metadata.annotations.k8s\.v1\.cni\.cncf\.io/network-status}'
kubectl -n $NS exec $POD -- ls /sys/class/net
kubectl -n $NS exec $POD -- cat /proc/net/route
kubectl -n $NS exec $POD -- python -c 'import ifaddr; [print(a.name, [i.ip for i in a.ips]) for a in ifaddr.get_adapters()]'
```

Expect `eth0` with a cluster address and `net1` with the static address. Then, from another machine on the VLAN, run `curl http://<static-ip>:8095/info`.

### Troubleshooting

| Symptom | Check |
| --- | --- |
| Pod stays `Pending` | The `nodeSelector` matches an existing label, tolerations cover taints, the PVC is bound on that node, and 2Gi of memory is free. |
| Pod stuck in `ContainerCreating` | `kubectl describe pod` events. Confirm the definition's name and namespace, that `multus.master` exists on that node, and that the CNI binaries are installed. |
| No network errors and only `eth0` exists | Multus is not the active CNI config on that node. |
| Static IP unreachable from the VLAN | VLAN tagging, prefix length, address conflicts, and whether you are testing from the host itself. |
| No speakers found | Confirm speakers share the VLAN and multicast is allowed. Keep the interface name clear of prefixes Music Assistant ignores, such as `cni`, `veth` and `docker`. |
| mDNS speakers appear, UPnP/DLNA speakers do not | Music Assistant 2.11 sends SSDP searches without choosing an interface, so they can leave over `eth0`. See the note below. |
| Speaker shows playing but is silent | **Published IP address** is still the `eth0` address, or traffic back to `<static-ip>` is blocked. |
| Volume or grouping misbehaves | Dynamic ports are blocked between the speakers and the pod. |
| Probes fail after changing settings | Restore binding to `0.0.0.0` and match the probe port. |

If discovery traffic leaves over `eth0`, send multicast through `net1`:

```yaml
multus:
  ipam:
    routes:
      - dst: 224.0.0.0/4
```

For an externally managed definition, add the same entry to its `ipam.routes`. Availability of a route without a gateway depends on your CNI plugin version.

Capture on the host's VLAN interface with `tcpdump -ni <nic>.7 'udp port 5353 or udp port 1900'` to see whether discovery reaches the wire. Set `LOG_LEVEL=debug` temporarily for more detail. More help is in the [troubleshooting guide](https://www.music-assistant.io/faq/troubleshooting/).

### Needs verification on your cluster

Rendering checks cover the manifests only. On a live cluster, confirm that Multus attaches `net1` with the static address, that the pod survives a recreated rollout, that speakers are discovered and play, that the Rancher form behaves in your dashboard version, and that shutdown finishes within the grace period.

Before installing, find out: the node label, VLAN subnet, prefix and free address, whether Multus and the plugins are present and where, whether a NetworkAttachmentDefinition already exists, and which StorageClass to use.

## Values

**Important**: When deploying an application Helm chart you can add more values from the common library chart [here](https://github.com/retsamedoc/helm-charts/tree/main/charts/common)

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| controllers.main.containers.main.env | object | See below | environment variables. |
| controllers.main.containers.main.env.LOG_LEVEL | string | `"info"` | Logging level: critical, error, warning, info, debug |
| controllers.main.containers.main.env.TZ | string | `"UTC"` | Set the container timezone |
| controllers.main.containers.main.image.pullPolicy | string | `"IfNotPresent"` | image pull policy |
| controllers.main.containers.main.image.repository | string | `"ghcr.io/music-assistant/server"` | image repository |
| controllers.main.containers.main.image.tag | string | `"2.11.3"` | image tag. Matches Chart.yaml appVersion. |
| controllers.main.containers.main.probes | object | See values.yaml | Health probes against the unauthenticated `/info` endpoint. Update `port` if you change the web server port inside Music Assistant. |
| controllers.main.containers.main.resources | object | See values.yaml | Container resources. Upstream requires at least 2 GB RAM and recommends 4 GB+. No CPU limit is set, so audio processing is not throttled. |
| controllers.main.pod.affinity | object | {} | Affinity rules for additional placement constraints. |
| controllers.main.pod.hostNetwork | bool | `false` | Use the node network namespace. Keep false; Multus requires false. |
| controllers.main.pod.nodeSelector | object | {} | Labels of the node whose NIC carries the speaker VLAN, e.g. `<label-key>: <label-value>`. Set this whenever Multus is enabled so the pod cannot land on another node. |
| controllers.main.pod.terminationGracePeriodSeconds | int | `60` | Seconds given to Music Assistant to stop playback and close its database. |
| controllers.main.pod.tolerations | list | [] | Tolerations, needed only if that node is tainted. |
| controllers.main.replicas | int | `1` | Number of pods. Keep 1. With Multus enabled, more than 1 is rejected. |
| controllers.main.strategy | string | `"Recreate"` | Deployment strategy. Recreate stops the old pod before the new one takes its static IP and PVC. |
| existingDataClaim | string | `""` | Name of an existing PVC in this namespace to mount at `/data` instead of creating one. Replaces `persistence.data` creation settings. Kept outside `persistence` because the common schema rejects `existingClaim` next to the default size and access mode. |
| ingress.main | object | See values.yaml | Ingress for the web UI only. It carries no discovery or audio traffic. `hosts[0].host` is required when enabled. A `tls` entry with empty `hosts` reuses the Ingress hosts; a wholly empty entry is ignored. Set `secretName`, or set `hosts` alone to use Traefik's default certificate. |
| multus.cniVersion | string | `"0.3.1"` | CNI spec version written to the generated config. |
| multus.createNetworkAttachmentDefinition | bool | `false` | Create the NetworkAttachmentDefinition. Leave false to use an existing one. Needs the Multus CRD (k8s.cni.cncf.io/v1) and the macvlan and static CNI plugins on the node. The settings below are only read when this is true. |
| multus.enabled | bool | `false` | Attach a secondary Multus interface to the pod. Requires Multus in the cluster. |
| multus.interface | string | `"net1"` | Name of the secondary interface inside the pod. Max 15 characters. Avoid prefixes such as cni, veth or docker: Music Assistant skips those for mDNS. |
| multus.ipam.address | string | `""` | Static IPv4 address with prefix length, e.g. `<address>/<prefix>`. Exclude it from DHCP. Required when creating the NAD. |
| multus.ipam.gateway | string | `""` | Gateway recorded for the address in the static IPAM config. The static plugin adds no route by itself; use `routes` to send traffic through a gateway. |
| multus.ipam.routes | list | [] | Extra IPv4 routes through the secondary interface, in CNI form: `- {dst: <cidr>, gw: <gateway>}`. `gw` is optional. |
| multus.master | string | `""` | Parent interface on the node for macvlan, e.g. `<nic>.<vlan>`. Required when creating the NAD. |
| multus.mode | string | `"bridge"` | macvlan mode: bridge, private, vepa or passthru. |
| multus.name | string | `""` | Name of the NetworkAttachmentDefinition. Required when Multus is enabled. |
| multus.namespace | string | `""` | Namespace of the NetworkAttachmentDefinition. Empty uses the release namespace. A namespace other than the release namespace requires Multus to allow it. |
| persistence | object | See values.yaml | Persistent storage. The image keeps settings, library and cache in `/data`. |
| persistence.data | object | See values.yaml | `/data` volume. Its name is fixed to the release full name so adding volumes later does not replace it. |
| persistence.data.accessMode | string | `"ReadWriteOnce"` | PVC access mode. Immutable after creation. |
| persistence.data.enabled | bool | `true` | Set false for disposable storage. |
| persistence.data.retain | bool | `true` | Keep the PVC when the release is uninstalled or persistence is disabled. |
| persistence.data.size | string | `"5Gi"` | PVC size. The cache also lives here, so increase it for large libraries. |
| persistence.data.storageClass | string | `""` | StorageClass. Empty uses the cluster default; "-" disables dynamic provisioning. Immutable after creation. |
| route.main | object | See values.yaml | Gateway API HTTPRoute alternative to Ingress. Needs Gateway API CRDs and an existing Gateway. TLS is configured on the Gateway listener. |
| service | object | See values.yaml | ClusterIP Service for in-cluster clients such as Home Assistant and for Ingress. Speakers on the VLAN connect straight to the secondary interface and do not use this Service. |

## Support

- Open an [issue](https://github.com/retsamedoc/helm-charts/issues/new/choose)

----------------------------------------------
Autogenerated from chart metadata using [helm-docs v1.14.2](https://github.com/norwoodj/helm-docs/releases/v1.14.2)
