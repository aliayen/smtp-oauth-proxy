{{- define "smtp-oauth-proxy.name" -}}
{{- .Chart.Name -}}
{{- end -}}

{{- define "smtp-oauth-proxy.fullname" -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "smtp-oauth-proxy.labels" -}}
app.kubernetes.io/name: {{ include "smtp-oauth-proxy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "smtp-oauth-proxy.selectorLabels" -}}
app.kubernetes.io/name: {{ include "smtp-oauth-proxy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "smtp-oauth-proxy.graphSecretName" -}}
{{- .Values.graph.existingSecretName | default (printf "%s-graph" (include "smtp-oauth-proxy.fullname" .)) -}}
{{- end -}}

{{- define "smtp-oauth-proxy.usersSecretName" -}}
{{- .Values.users.existingSecretName | default (printf "%s-users" (include "smtp-oauth-proxy.fullname" .)) -}}
{{- end -}}

{{- define "smtp-oauth-proxy.tlsSecretName" -}}
{{- .Values.tls.existingSecretName | default (printf "%s-tls" (include "smtp-oauth-proxy.fullname" .)) -}}
{{- end -}}
