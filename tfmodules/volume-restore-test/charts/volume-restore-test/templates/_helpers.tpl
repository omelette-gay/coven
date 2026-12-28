{{/* The scratch volume, PV, claim and pod, which are the only ones the test can delete */}}
{{- define "volume-restore-test.scratch-name" -}}
restore-test-{{ .Release.Name }}
{{- end }}

{{- define "volume-restore-test.pod-security" -}}
runAsNonRoot: true
runAsUser: 65534
runAsGroup: 65534
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "volume-restore-test.container-security" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{- define "volume-restore-test.node-selector" -}}
{{- if .Values.zone }}{{ dict "topology.kubernetes.io/zone" .Values.zone | toJson }}{{ else }}{}{{ end }}
{{- end }}

{{/* Checks the restored volume. restore.py adds the volume, and its name and owner. There's no fsGroup, as that would make
     the kubelet change every file on the volume before the pod starts */}}
{{- define "volume-restore-test.pod" -}}
apiVersion: v1
kind: Pod
metadata:
  labels:
    # The network policy in the longhorn module cuts pods with this label off
    app.kubernetes.io/name: volume-restore-check
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  enableServiceLinks: false
  nodeSelector: {{ include "volume-restore-test.node-selector" . }}
  tolerations: {{ toJson .Values.tolerations }}
  securityContext: {{- include "volume-restore-test.pod-security" . | nindent 4 }}
  containers:
    - name: check
      image: {{ required "image is required" .Values.image | quote }}
      command: [python, /scripts/check.py]
      resources:
        requests: { cpu: 10m, memory: 32Mi }
      securityContext: {{- include "volume-restore-test.container-security" . | nindent 8 }}
      volumeMounts:
        - { name: restored, mountPath: /restored, readOnly: true }
        - { name: scripts, mountPath: /scripts, readOnly: true }
  volumes:
    - name: scripts
      configMap:
        name: {{ .Release.Name }}
{{- end }}
