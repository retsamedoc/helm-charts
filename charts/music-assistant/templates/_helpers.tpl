{{/*
Value for k8s.v1.cni.cncf.io/networks: [namespace/]name@interface
*/}}
{{- define "music-assistant.multus.network" -}}
{{- $m := .Values.multus -}}
{{- with $m.namespace }}{{ . }}/{{ end }}{{ $m.name }}@{{ $m.interface }}
{{- end -}}

{{- define "music-assistant.validate.ipv4" -}}
{{- $octet := "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])" -}}
{{- if not (regexMatch (printf `^%s(\.%s){3}$` $octet $octet) (toString .value)) -}}
{{- fail (printf "%s must be an IPv4 address without a prefix, got %q" .field (toString .value)) -}}
{{- end -}}
{{- end -}}

{{- define "music-assistant.validate.cidr" -}}
{{- $octet := "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])" -}}
{{- if not (regexMatch (printf `^%s(\.%s){3}/(3[0-2]|[12]?[0-9])$` $octet $octet) (toString .value)) -}}
{{- fail (printf "%s must be an IPv4 address with prefix length (<address>/<prefix>), got %q" .field (toString .value)) -}}
{{- end -}}
{{- end -}}

{{/*
Validate Multus values and hand the annotation and NAD to the common library.
This mutates .Values, so it must run after retsamedoc.common.loader.init.
*/}}
{{- define "music-assistant.multus.apply" -}}
{{- $root := . -}}
{{- $m := .Values.multus | default dict -}}
{{- if $m.enabled -}}
  {{- $cniKey := "k8s.v1.cni.cncf.io/networks" -}}
  {{- $name := required "multus.name is required when multus.enabled is true" $m.name -}}
  {{- $iface := required "multus.interface is required when multus.enabled is true" $m.interface -}}
  {{- if not (regexMatch `^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$` $name) -}}
    {{- fail "multus.name must be a lowercase DNS name without namespace or @interface" -}}
  {{- end -}}
  {{- if not (regexMatch `^[A-Za-z0-9_-][A-Za-z0-9._-]{0,14}$` $iface) -}}
    {{- fail "multus.interface must be a valid interface name of at most 15 characters" -}}
  {{- end -}}
  {{- if has $iface (list "eth0" "lo") -}}
    {{- fail (printf "multus.interface cannot be %q; pick another name such as net1" $iface) -}}
  {{- end -}}

  {{- $controller := required "controllers.main is required when multus.enabled is true" (get (.Values.controllers | default dict) "main") -}}
  {{- $pod := $controller.pod | default dict -}}
  {{- $_ := set $controller "pod" $pod -}}
  {{- $ctx := dict "rootContext" $root "controllerObject" $controller -}}

  {{- if eq (include "retsamedoc.common.lib.pod.getOption" (dict "ctx" $ctx "option" "hostNetwork" "default" false)) "true" -}}
    {{- fail "controllers.main.pod.hostNetwork must be false when multus.enabled is true" -}}
  {{- end -}}
  {{/* An existing NAD is opaque to the chart, so treat every attachment as holding one fixed address. */}}
  {{- if ne ($controller.type | default "deployment") "deployment" -}}
    {{- fail "controllers.main.type must be deployment when multus.enabled is true" -}}
  {{- end -}}
  {{- if hasKey $controller "replicas" -}}
    {{- if or (kindIs "invalid" $controller.replicas) (gt (int $controller.replicas) 1) -}}
      {{- fail "controllers.main.replicas must be 1 (or 0) when multus.enabled is true: pods would collide on the static IP" -}}
    {{- end -}}
  {{- end -}}
  {{- if $controller.horizontalPodAutoscaler -}}
    {{- fail "controllers.main.horizontalPodAutoscaler is not allowed when multus.enabled is true: only one pod can use the static IP" -}}
  {{- end -}}
  {{- if ne ($controller.strategy | default "") "Recreate" -}}
    {{- fail "controllers.main.strategy must be Recreate when multus.enabled is true, so two pods never hold the static IP at once" -}}
  {{- end -}}

  {{/* Start from the effective annotations; pod-level ones otherwise replace defaultPodOptions. */}}
  {{- $annotations := include "retsamedoc.common.lib.pod.getOption" (dict "ctx" $ctx "option" "annotations") | fromYaml -}}
  {{- if hasKey $annotations $cniKey -}}
    {{- fail (printf "%s is already set in pod annotations; remove it or set multus.enabled=false" $cniKey) -}}
  {{- end -}}
  {{- $_ := set $annotations $cniKey (include "music-assistant.multus.network" $root) -}}

  {{- if $m.createNetworkAttachmentDefinition -}}
    {{- $master := required "multus.master is required when multus.createNetworkAttachmentDefinition is true" $m.master -}}
    {{- $mode := $m.mode | default "bridge" -}}
    {{- if not (has $mode (list "bridge" "private" "vepa" "passthru")) -}}
      {{- fail "multus.mode must be one of bridge, private, vepa, passthru" -}}
    {{- end -}}
    {{- $ipamValues := $m.ipam | default dict -}}
    {{- $address := required "multus.ipam.address is required when multus.createNetworkAttachmentDefinition is true" $ipamValues.address -}}
    {{- include "music-assistant.validate.cidr" (dict "field" "multus.ipam.address" "value" $address) -}}
    {{- $entry := dict "address" $address -}}
    {{- with $ipamValues.gateway -}}
      {{- include "music-assistant.validate.ipv4" (dict "field" "multus.ipam.gateway" "value" .) -}}
      {{- $_ := set $entry "gateway" . -}}
    {{- end -}}
    {{- $ipam := dict "type" "static" "addresses" (list $entry) -}}
    {{- $routes := list -}}
    {{- range $i, $route := ($ipamValues.routes | default list) -}}
      {{- $field := printf "multus.ipam.routes[%d]" $i -}}
      {{- include "music-assistant.validate.cidr" (dict "field" (printf "%s.dst" $field) "value" ($route.dst | default "")) -}}
      {{- $r := dict "dst" $route.dst -}}
      {{- with $route.gw -}}
        {{- include "music-assistant.validate.ipv4" (dict "field" (printf "%s.gw" $field) "value" .) -}}
        {{- $_ := set $r "gw" . -}}
      {{- end -}}
      {{- $routes = append $routes $r -}}
    {{- end -}}
    {{- if $routes -}}
      {{- $_ := set $ipam "routes" $routes -}}
    {{- end -}}

    {{- $config := dict "cniVersion" ($m.cniVersion | default "0.3.1") "name" $name "type" "macvlan" "master" $master "mode" $mode "ipam" $ipam | mustToJson -}}
    {{- $manifest := dict
      "apiVersion" "k8s.cni.cncf.io/v1"
      "kind" "NetworkAttachmentDefinition"
      "metadata" (dict "namespace" ($m.namespace | default .Release.Namespace))
      "spec" (dict "config" $config)
    -}}
    {{- $raw := .Values.rawResources | default dict -}}
    {{- $_ := set $raw "multus-nad" (dict "forceRename" $name "manifest" $manifest) -}}
    {{- $_ := set .Values "rawResources" $raw -}}
    {{/* Multus reads the NAD only at pod creation, so a changed config needs a new pod. */}}
    {{- $_ := set $annotations "checksum/multus-nad" (sha256sum $config) -}}
  {{- end -}}
  {{- $_ := set $pod "annotations" $annotations -}}
{{- end -}}
{{- end -}}

{{- define "music-assistant.storage.pinName" -}}
{{/* Common appends the PVC identifier once a second PVC exists, which would replace this volume. */}}
{{- with (get (.Values.persistence | default dict) "data") -}}
  {{- if $.Values.existingDataClaim -}}
    {{- if or (and (hasKey . "enabled") (not .enabled)) (ne (.type | default "persistentVolumeClaim") "persistentVolumeClaim") -}}
      {{- fail "existingDataClaim requires persistence.data to be an enabled persistentVolumeClaim" -}}
    {{- end -}}
    {{- $_ := set . "existingClaim" $.Values.existingDataClaim -}}
  {{- end -}}
  {{- if not (or .forceRename .prefix .suffix) -}}
    {{- $_ := set . "forceRename" (include "retsamedoc.common.lib.chart.names.fullname" $ | lower) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{- define "music-assistant.ingress.prepare" -}}
{{- range $id, $ing := (.Values.ingress | default dict) -}}
  {{- if and (kindIs "map" $ing) (or (not (hasKey $ing "enabled")) $ing.enabled) (not $ing.defaultBackend) -}}
    {{- if and (eq $id "main") (empty $ing.hosts) -}}
      {{- fail "ingress.main.hosts[0].host is required when ingress.main is enabled" -}}
    {{- end -}}
    {{- $hosts := list -}}
    {{- range ($ing.hosts | default list) -}}
      {{- if not .host -}}
        {{- fail (printf "ingress.%s.hosts[].host is required when ingress.%s is enabled" $id $id) -}}
      {{- end -}}
      {{- $hosts = append $hosts .host -}}
    {{- end -}}
    {{- if eq $id "main" -}}
      {{- $tls := list -}}
      {{- range ($ing.tls | default list) -}}
        {{- if or .hosts .secretName -}}
          {{- $_ := set . "hosts" (.hosts | default $hosts) -}}
          {{- $tls = append $tls . -}}
        {{- end -}}
      {{- end -}}
      {{- $_ := set $ing "tls" $tls -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
