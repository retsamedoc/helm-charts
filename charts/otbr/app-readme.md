# OpenThread Border Router

OpenThread Border Router (OTBR) joins a Thread radio coprocessor to a LAN or VLAN and provides IPv6 routing, DNS-SD, NAT64 and commissioning.

OTBR needs a serial radio such as `/dev/ttyACM0` and direct Layer 2 access to the network used by Matter controllers. Set `otbr.radio.device`, attach that network with `multus` or `hostNetwork`, and pin the pod to the node that has the radio. The chart then configures devices, privileges, sysctls and storage. A default install has no radio and will not form a Thread network.

Connect Home Assistant to the REST API on port **8081**, for example `http://<release>.<namespace>.svc.cluster.local:8081` when using Multus or `http://<node-ip>:8081` with `hostNetwork`.

Primary targets: k3s + Rancher. See the chart README for examples.
