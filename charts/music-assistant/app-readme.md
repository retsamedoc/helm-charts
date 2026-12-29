# Music Assistant

Runs the official Music Assistant server (`ghcr.io/music-assistant/server`) on k3s. The pod keeps its normal cluster interface and can get a second Multus macvlan interface with a fixed IPv4 address on the speakers' VLAN.

Before enabling that interface, install Multus and the `macvlan` and `static` CNI plugins, label the node that carries the VLAN, and exclude an address from DHCP.

- **Scheduling:** enter the label of that node.
- **Speaker network:** reuse a NetworkAttachmentDefinition or let the chart create one.
- **After install:** in Music Assistant open Settings → System → Network and set the Published IP address and Internal URL to the static address.

The web UI is on port 8095. Ingress serves only the UI. Settings under **Storage** and **Web UI** control `/data` and Traefik; edit the YAML for tolerations, affinity, extra routes and HTTPRoute.

The Music Assistant team does not officially support Kubernetes installs. See the chart README for full instructions.
