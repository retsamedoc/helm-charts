{{/* Interface names, addresses and device paths are interpolated into shell scripts. */}}
{{- define "otbr.validate.interface" -}}
{{- if not (regexMatch `^[A-Za-z0-9_][A-Za-z0-9._-]{0,14}$` (toString .value)) -}}
{{- fail (printf "%s must be a valid interface name of at most 15 characters, got %q" .field (toString .value)) -}}
{{- end -}}
{{- end -}}

{{- define "otbr.validate.ip" -}}
{{- $octet := "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])" -}}
{{- $re := printf `^(%s(\.%s){3}|[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*)$` $octet $octet -}}
{{- if not (regexMatch $re (toString .value)) -}}
{{- fail (printf "%s must be an IPv4 or IPv6 address without a prefix, got %q" .field (toString .value)) -}}
{{- end -}}
{{- end -}}

{{- define "otbr.validate.cidr" -}}
{{- $octet := "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])" -}}
{{- $re := printf `^(%s(\.%s){3}/(3[0-2]|[12]?[0-9])|[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*/(12[0-8]|1[01][0-9]|[1-9]?[0-9]))$` $octet $octet -}}
{{- if not (regexMatch $re (toString .value)) -}}
{{- fail (printf "%s must be an IPv4 or IPv6 address with prefix length (<address>/<prefix>), got %q" .field (toString .value)) -}}
{{- end -}}
{{- end -}}

{{- define "otbr.multus.name" -}}
{{- $m := .Values.multus -}}
{{- if $m.name -}}
{{- $m.name -}}
{{- else if $m.createNetworkAttachmentDefinition -}}
{{- printf "%s-lan" (include "retsamedoc.common.lib.chart.names.fullname" . | lower) -}}
{{- else -}}
{{- fail "multus.name is required for an existing NetworkAttachmentDefinition; set it, or set multus.createNetworkAttachmentDefinition=true and multus.master" -}}
{{- end -}}
{{- end -}}

{{- define "otbr.vlan.interface" -}}
{{- $name := printf "%s.%d" .master .id -}}
{{- if gt (len $name) 15 -}}
{{- $name = printf "vlan%d-%s" .id (sha256sum .master | trunc 5) -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{/*
Translate otbr.* and multus.* into common library values.
This mutates .Values, so it must run after retsamedoc.common.loader.init.
Generated manifests that sit outside the common library are returned as YAML.
*/}}
{{- define "otbr.apply" -}}
{{- $root := . -}}
{{- $o := .Values.otbr | default dict -}}
{{- $radio := $o.radio | default dict -}}
{{- $m := .Values.multus | default dict -}}
{{- if or $radio.device $m.enabled -}}
{{- $manifests := list -}}

{{- $controller := required "controllers.main is required by otbr.radio and multus" (get (.Values.controllers | default dict) "main") -}}
{{- $container := required "controllers.main.containers.main is required by otbr.radio and multus" (get ($controller.containers | default dict) "main") -}}
{{- $pod := $controller.pod | default dict -}}
{{- $_ := set $controller "pod" $pod -}}
{{- $ctx := dict "rootContext" $root "controllerObject" $controller -}}
{{- $hostNetwork := eq (include "retsamedoc.common.lib.pod.getOption" (dict "ctx" $ctx "option" "hostNetwork" "default" false)) "true" -}}

{{- $env := $container.env | default dict -}}
{{- if not (kindIs "map" $env) -}}
  {{- fail "controllers.main.containers.main.env must be a map when otbr.radio or multus is used" -}}
{{- end -}}
{{- $_ := set $container "env" $env -}}
{{- $persistence := .Values.persistence | default dict -}}
{{- $_ := set .Values "persistence" $persistence -}}

{{- $threadIf := get $env "OT_THREAD_IF" | default "wpan0" -}}

{{/* Radio */}}
{{- if $radio.device -}}
  {{- $device := toString $radio.device -}}
  {{- if not (regexMatch `^/dev/[A-Za-z0-9_./:+-]+$` $device) -}}
    {{- fail (printf "otbr.radio.device must be a device path under /dev, got %q" $device) -}}
  {{- end -}}
  {{- $baud := $radio.baudRate | default 1000000 -}}
  {{/* Plain toString prints float64 1000000 as 1e+06. */}}
  {{- $baud = toJson $baud | trimAll `"` -}}
  {{- if not (regexMatch `^[1-9][0-9]*$` $baud) -}}
    {{- fail (printf "otbr.radio.baudRate must be a positive integer, got %q" $baud) -}}
  {{- end -}}
  {{/* A fixed mount keeps ':' in /dev/serial/by-id names out of the radio URL. */}}
  {{- $mount := "/dev/ttyRCP" -}}
  {{- $url := printf "spinel+hdlc+uart://%s?uart-baudrate=%s" $mount $baud -}}
  {{- if $radio.flowControl -}}
    {{- $url = printf "%s&uart-flow-control" $url -}}
  {{- end -}}
  {{- if hasKey $persistence "rcp" -}}
    {{- fail "otbr.radio.device already mounts the radio; remove persistence.rcp or clear otbr.radio.device" -}}
  {{- end -}}
  {{- $_ := set $persistence "rcp" (dict "enabled" true "type" "hostPath" "hostPath" $device "hostPathType" "CharDevice" "globalMounts" (list (dict "path" $mount))) -}}
  {{- if not (hasKey $env "OT_RCP_DEVICE") -}}
    {{- $_ := set $env "OT_RCP_DEVICE" $url -}}
  {{- end -}}
{{- else if not (hasKey $env "OT_RCP_DEVICE") -}}
  {{- fail "otbr.radio.device is required when multus.enabled is true" -}}
{{- end -}}
{{- if not (hasKey $persistence "tun") -}}
  {{- $_ := set $persistence "tun" (dict "enabled" true "type" "hostPath" "hostPath" "/dev/net/tun" "hostPathType" "CharDevice" "globalMounts" (list (dict "path" "/dev/net/tun"))) -}}
{{- end -}}

{{/* Multus */}}
{{- $iface := $o.infrastructureInterface | default "" -}}
{{- if $m.enabled -}}
  {{- $cniKey := "k8s.v1.cni.cncf.io/networks" -}}
  {{- $name := include "otbr.multus.name" $root -}}
  {{- $multusIf := required "multus.interface is required when multus.enabled is true" $m.interface -}}
  {{- include "otbr.validate.interface" (dict "field" "multus.interface" "value" $multusIf) -}}
  {{- if not (regexMatch `^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$` $name) -}}
    {{- fail "multus.name must be a lowercase DNS name without namespace or @interface" -}}
  {{- end -}}
  {{- if has $multusIf (list "eth0" "lo") -}}
    {{- fail (printf "multus.interface cannot be %q; pick another name such as net1" $multusIf) -}}
  {{- end -}}
  {{- if $hostNetwork -}}
    {{- fail "controllers.main.pod.hostNetwork must be false when multus.enabled is true" -}}
  {{- end -}}
  {{- range $label, $value := (dict "otbr.infrastructureInterface" $iface "OT_INFRA_IF" (get $env "OT_INFRA_IF" | default "")) -}}
    {{- if and $value (ne $value $multusIf) -}}
      {{- fail (printf "%s=%s conflicts with multus.interface=%s; remove %s" $label (toString $value) $multusIf $label) -}}
    {{- end -}}
  {{- end -}}
  {{- $iface = $multusIf -}}
  {{- if ne ($controller.strategy | default "") "Recreate" -}}
    {{- fail "controllers.main.strategy must be Recreate when multus.enabled is true, so two pods never share the radio or a static address" -}}
  {{- end -}}

  {{/* Start from the effective annotations; pod-level ones otherwise replace defaultPodOptions. */}}
  {{- $annotations := include "retsamedoc.common.lib.pod.getOption" (dict "ctx" $ctx "option" "annotations") | fromYaml -}}
  {{- if hasKey $annotations $cniKey -}}
    {{- fail (printf "%s is already set in pod annotations; remove it and use multus.name" $cniKey) -}}
  {{- end -}}
  {{- $network := $name -}}
  {{- with $m.namespace }}{{ $network = printf "%s/%s" . $name }}{{ end -}}
  {{- $_ := set $annotations $cniKey (printf "%s@%s" $network $multusIf) -}}

  {{- $vlan := 0 -}}
  {{- if $m.vlanId -}}
    {{- if not (regexMatch `^[1-9][0-9]{0,3}$` (toString $m.vlanId)) -}}
      {{- fail (printf "multus.vlanId must be an integer from 1 to 4094, got %q" (toString $m.vlanId)) -}}
    {{- end -}}
    {{- $vlan = int $m.vlanId -}}
    {{- if gt $vlan 4094 -}}
      {{- fail (printf "multus.vlanId must be an integer from 1 to 4094, got %d" $vlan) -}}
    {{- end -}}
  {{- end -}}

  {{- if $m.createNetworkAttachmentDefinition -}}
    {{- $master := required "multus.master is required when multus.createNetworkAttachmentDefinition is true" $m.master -}}
    {{- include "otbr.validate.interface" (dict "field" "multus.master" "value" $master) -}}
    {{- $type := $m.type | default "macvlan" -}}
    {{- $modes := dict "macvlan" (list "bridge" "private" "vepa") "ipvlan" (list "l2") -}}
    {{- if not (hasKey $modes $type) -}}
      {{- fail "multus.type must be macvlan or ipvlan" -}}
    {{- end -}}
    {{- $mode := $m.mode | default (first (get $modes $type)) -}}
    {{- if not (has $mode (get $modes $type)) -}}
      {{- fail (printf "multus.mode for %s must be one of: %s" $type (join ", " (get $modes $type))) -}}
    {{- end -}}

    {{- $ipamValues := $m.ipam | default dict -}}
    {{- $ipam := dict -}}
    {{- with $ipamValues.addresses -}}
      {{- $entries := list -}}
      {{- range $i, $address := . -}}
        {{- include "otbr.validate.cidr" (dict "field" (printf "multus.ipam.addresses[%d]" $i) "value" $address) -}}
        {{- $entries = append $entries (dict "address" (toString $address)) -}}
      {{- end -}}
      {{- $ipam = dict "type" "static" "addresses" $entries -}}
    {{- end -}}

    {{- $parent := $master -}}
    {{- if $vlan -}}
      {{- $parent = include "otbr.vlan.interface" (dict "master" $master "id" $vlan) -}}
      {{- $manifests = append $manifests (include "otbr.vlan.daemonset" (dict "root" $root "ctx" $ctx "image" $container.image "master" $master "id" $vlan "interface" $parent)) -}}
    {{- end -}}

    {{- $config := dict "cniVersion" ($m.cniVersion | default "1.0.0") "name" $name "type" $type "master" $parent "mode" $mode "ipam" $ipam | mustToJson -}}
    {{- $labels := include "retsamedoc.common.lib.metadata.allLabels" $root | fromYaml -}}
    {{- $nad := dict
      "apiVersion" "k8s.cni.cncf.io/v1"
      "kind" "NetworkAttachmentDefinition"
      "metadata" (dict "name" $name "namespace" ($m.namespace | default .Release.Namespace) "labels" $labels)
      "spec" (dict "config" $config)
    -}}
    {{- $manifests = append $manifests (toYaml $nad) -}}
    {{/* Multus reads the NAD only at pod creation, so a changed config needs a new pod. */}}
    {{- $_ := set $annotations "checksum/multus-nad" (sha256sum $config) -}}
  {{- else if or $m.master $vlan -}}
    {{- fail "multus.master and multus.vlanId are only used when multus.createNetworkAttachmentDefinition is true" -}}
  {{- end -}}
  {{- $_ := set $pod "annotations" $annotations -}}
{{- end -}}

{{/* Backbone */}}
{{- $envIface := get $env "OT_INFRA_IF" -}}
{{- if $envIface -}}
  {{- if and $iface (ne $envIface $iface) -}}
    {{- fail (printf "OT_INFRA_IF=%s conflicts with otbr.infrastructureInterface=%s" (toString $envIface) $iface) -}}
  {{- end -}}
  {{- $iface = $envIface -}}
{{- end -}}
{{- if not $iface -}}
  {{- fail "Set multus.enabled or otbr.infrastructureInterface: OTBR needs a backbone interface on the LAN" -}}
{{- end -}}
{{- include "otbr.validate.interface" (dict "field" "otbr.infrastructureInterface" "value" $iface) -}}
{{- if eq $iface $threadIf -}}
  {{- fail (printf "The backbone interface cannot be the Thread interface %q" $iface) -}}
{{- end -}}
{{- $_ := set $env "OT_INFRA_IF" $iface -}}

{{/* Access, storage, privileges */}}
{{- if and $o.exposeRestApi (not (hasKey $env "OT_REST_LISTEN_ADDR")) -}}
  {{- $_ := set $env "OT_REST_LISTEN_ADDR" "0.0.0.0" -}}
{{- end -}}
{{- if and $o.exposeWebUi (not (hasKey $env "OT_WEB_LISTEN_ADDR")) -}}
  {{- $_ := set $env "OT_WEB_LISTEN_ADDR" "0.0.0.0" -}}
{{- end -}}
{{- if $o.persistData -}}
  {{- with get $persistence "data" -}}
    {{- $_ := set . "enabled" true -}}
  {{- end -}}
{{- end -}}
{{- if and (not $container.securityContext) (not (dig "defaultContainerOptions" "securityContext" nil $controller)) -}}
  {{/* hostPath character devices are blocked by the device cgroup without privileges. */}}
  {{- $_ := set $container "securityContext" (dict "privileged" true "capabilities" (dict "add" (list "NET_ADMIN" "NET_RAW"))) -}}
{{- end -}}

{{/* Network preparation */}}
{{- $routes := list -}}
{{- if $m.enabled -}}
  {{- $routes = $m.routes | default list -}}
{{- end -}}
{{- if or $o.configureSysctls $routes -}}
  {{- $script := list
    "set -eu"
    (printf "IFACE=%s" $iface)
    `PROC=/proc/sys/net`
    `if ! ip link show dev "$IFACE" >/dev/null 2>&1; then`
    `  echo "Backbone interface $IFACE not found. Check the Multus attachment or otbr.infrastructureInterface." >&2`
    `  ip -o link show >&2`
    `  exit 1`
    `fi`
  -}}
  {{- if $o.configureSysctls -}}
    {{- $conf := `"$PROC"/ipv6/conf/"$IFACE"` -}}
    {{- $script = concat $script (list
      `setctl() { echo "$2" > "$1"; echo "$1 = $2"; }`
      `if [ ! -d "$PROC/ipv6/conf/all" ]; then echo "IPv6 is disabled in the kernel." >&2; exit 1; fi`) -}}
    {{- if not $hostNetwork -}}
      {{/* Some CNIs disable IPv6 pod-wide on IPv4-only clusters. */}}
      {{- $script = append $script (printf `setctl %s/disable_ipv6 0` $conf) -}}
    {{- end -}}
    {{- $script = concat $script (list
      `setctl "$PROC/ipv4/ip_forward" 1`
      `# accept_ra=2 goes first so learned routes survive enabling forwarding.`
      (printf `setctl %s/accept_ra 2` $conf)
      `# Missing on kernels built without CONFIG_IPV6_ROUTE_INFO.`
      (printf `if [ -e %[1]s/accept_ra_rt_info_max_plen ]; then setctl %[1]s/accept_ra_rt_info_max_plen 64; else echo "Warning: kernel lacks accept_ra_rt_info_max_plen (CONFIG_IPV6_ROUTE_INFO)." >&2; fi` $conf)
      `setctl "$PROC/ipv6/conf/all/forwarding" 1`) -}}
  {{- end -}}
  {{- range $i, $route := $routes -}}
    {{- $field := printf "multus.routes[%d]" $i -}}
    {{- $dst := toString ($route.dst | default "") -}}
    {{- include "otbr.validate.cidr" (dict "field" (printf "%s.dst" $field) "value" $dst) -}}
    {{- $v6 := contains ":" $dst -}}
    {{- if eq $dst "0.0.0.0/0" -}}
      {{- fail (printf "%s.dst cannot be 0.0.0.0/0; the IPv4 default route stays on the cluster interface" $field) -}}
    {{- end -}}
    {{- $cmd := printf "ip %s route replace %s" (ternary "-6" "-4" $v6) $dst -}}
    {{- with $route.gw -}}
      {{- include "otbr.validate.ip" (dict "field" (printf "%s.gw" $field) "value" .) -}}
      {{- if ne $v6 (contains ":" .) -}}
        {{- fail (printf "%s: dst and gw must use the same IP version" $field) -}}
      {{- end -}}
      {{- $cmd = printf "%s via %s" $cmd . -}}
    {{- end -}}
    {{- $cmd = printf `%s dev "$IFACE"` $cmd -}}
    {{/* A metric of its own keeps an existing cluster default route intact. */}}
    {{- if eq $dst "::/0" -}}
      {{- $cmd = printf "%s metric 2048" $cmd -}}
    {{- end -}}
    {{- $script = concat $script (list $cmd (printf "echo '%s'" (replace `"$IFACE"` $iface $cmd))) -}}
  {{- end -}}

  {{- $inits := $controller.initContainers | default dict -}}
  {{- if not (hasKey $inits "prepare-network") -}}
    {{- $_ := set $inits "prepare-network" (dict
      "enabled" true
      "image" (deepCopy $container.image)
      "command" (list "/bin/bash" "-c" (join "\n" $script))
      "securityContext" (dict "privileged" true "runAsUser" 0)
    ) -}}
  {{- end -}}
  {{- $_ := set $controller "initContainers" $inits -}}
{{- end -}}

{{- range $manifests }}
---
{{ . }}
{{ end -}}
{{- end -}}
{{- end -}}

{{/*
CNI attaches the interface before any container in the pod starts, and the CNI
vlan plugin allows only one pod per VLAN on a node. A separate host-network pod
therefore keeps a shared parent interface in place, including after a reboot.
*/}}
{{- define "otbr.vlan.daemonset" -}}
{{- $root := .root -}}
{{- $name := printf "%s-vlan" (include "retsamedoc.common.lib.chart.names.fullname" $root | lower | trunc 58 | trimSuffix "-") -}}
{{- $labels := dict "app.kubernetes.io/name" "otbr-vlan" "app.kubernetes.io/instance" $root.Release.Name -}}
{{- $script := `
set -eu
trap 'exit 0' TERM INT
find_vlan() {
  ip -d -o link show type vlan | awk -v master="$MASTER" -v id="$VLAN_ID" '{
    n = split($2, a, "@"); sub(/:$/, "", a[2])
    if (n != 2 || a[2] != master) next
    for (i = 3; i < NF; i++)
      if ($i == "vlan" && $(i+1) == "protocol" && $(i+2) == "802.1Q" && $(i+3) == "id" && $(i+4) == id) print a[1]
  }'
}
missing=""
while true; do
  if ! ip link show dev "$MASTER" >/dev/null 2>&1; then
    if [ -z "$missing" ]; then echo "Interface $MASTER not found on this node; skipping." >&2; missing=1; fi
  else
    missing=""
    found=$(find_vlan)
    if [ -z "$found" ]; then
      if ip link show dev "$VLAN_IF" >/dev/null 2>&1; then
        echo "$VLAN_IF exists but is not VLAN $VLAN_ID on $MASTER." >&2; exit 1
      fi
      # The node only carries frames; it needs no IPv6 address on this VLAN.
      ip link add link "$MASTER" name "$VLAN_IF" type vlan id "$VLAN_ID"
      ip link set dev "$VLAN_IF" addrgenmode none || true
      echo "Created $VLAN_IF"
    elif [ "$found" != "$VLAN_IF" ]; then
      echo "VLAN $VLAN_ID on $MASTER already exists as $found. Set multus.master=$found and multus.vlanId=0." >&2; exit 1
    fi
    ip link set dev "$VLAN_IF" up
  fi
  sleep 30 &
  wait $!
done
` -}}
{{- $container := dict
  "name" "vlan"
  "image" (include "retsamedoc.common.lib.imageSpecificationToImage" (dict "rootContext" $root "imageSpec" .image))
  "command" (list "/bin/bash" "-c" (trim $script))
  "env" (list (dict "name" "MASTER" "value" .master) (dict "name" "VLAN_ID" "value" (toString .id)) (dict "name" "VLAN_IF" "value" .interface))
  "securityContext" (dict "runAsUser" 0 "allowPrivilegeEscalation" false "readOnlyRootFilesystem" true "capabilities" (dict "drop" (list "ALL") "add" (list "NET_ADMIN")))
  "terminationMessagePolicy" "FallbackToLogsOnError"
  "resources" (dict "requests" (dict "cpu" "5m" "memory" "16Mi") "limits" (dict "memory" "64Mi"))
-}}
{{- with .image.pullPolicy }}{{ $_ := set $container "imagePullPolicy" . }}{{ end -}}
{{- $spec := dict "hostNetwork" true "dnsPolicy" "ClusterFirstWithHostNet" "automountServiceAccountToken" false "enableServiceLinks" false "containers" (list $container) -}}
{{- range $option := (list "nodeSelector" "tolerations" "imagePullSecrets" "priorityClassName") -}}
  {{- with (include "retsamedoc.common.lib.pod.getOption" (dict "ctx" $.ctx "option" $option)) -}}
    {{- $_ := set $spec $option (get (fromYaml (printf "v:\n%s" (indent 2 .))) "v") -}}
  {{- end -}}
{{- end -}}
{{- $affinity := tpl (include "retsamedoc.common.lib.pod.getOption" (dict "ctx" .ctx "option" "affinity")) $root | fromYaml -}}
{{- with (dig "nodeAffinity" "requiredDuringSchedulingIgnoredDuringExecution" nil $affinity) -}}
  {{- $_ := set $spec "affinity" (dict "nodeAffinity" (dict "requiredDuringSchedulingIgnoredDuringExecution" .)) -}}
{{- end -}}
{{- dict
  "apiVersion" "apps/v1"
  "kind" "DaemonSet"
  "metadata" (dict "name" $name "namespace" $root.Release.Namespace "labels" (include "retsamedoc.common.lib.metadata.allLabels" $root | fromYaml))
  "spec" (dict "selector" (dict "matchLabels" $labels) "template" (dict "metadata" (dict "labels" $labels) "spec" $spec))
| toYaml -}}
{{- end -}}
