{{/* The network policy in the cnpg module lets pods with this label reach the restored databases */}}
{{- define "postgres-restore-test.job-labels" -}}
app.kubernetes.io/name: postgres-restore-test
{{- end }}

{{- define "postgres-restore-test.container-security" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{- define "postgres-restore-test.job-env" -}}
- name: NAMESPACE
  valueFrom: { fieldRef: { fieldPath: metadata.namespace } }
- name: JOB_NAME
  valueFrom: { fieldRef: { fieldPath: "metadata.labels['batch.kubernetes.io/job-name']" } }
{{- end }}

{{/* What the backup is restored into. restore.py adds its name, owner and password, and any target time */}}
{{- define "postgres-restore-test.cluster" -}}
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
spec:
  instances: 1
  enableSuperuserAccess: true
  imageCatalogRef:
    apiGroup: postgresql.cnpg.io
    kind: ClusterImageCatalog
    name: {{ required "imageCatalog is required" .Values.imageCatalog | quote }}
    major: {{ required "postgresqlMajor is required" .Values.postgresqlMajor }}
  storage:
    size: {{ required "storageSize is required" .Values.storageSize | quote }}
  resources:
    requests: { cpu: 15m, memory: 192Mi }
  {{- /* CNPG would keep restarting the cluster if either of these were empty */}}
  {{- if or .Values.nodeSelector .Values.tolerations }}
  affinity:
    {{- with .Values.nodeSelector }}
    nodeSelector: {{- toJson . | nindent 6 }}
    {{- end }}
    {{- with .Values.tolerations }}
    tolerations: {{- toJson . | nindent 6 }}
    {{- end }}
  {{- end }}
  # The restored postgresql.conf may rely on these to start
  postgresql:
    parameters: {{- toJson .Values.postgresqlParameters | nindent 6 }}
  bootstrap:
    recovery:
      source: backup
  # Only for recovery. The plugin must never be in the cluster's own `plugins`, or it would archive to the bucket
  externalClusters:
    - name: backup
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: {{ .Release.Name | quote }}
          serverName: {{ required "backup.serverName is required" .Values.backup.serverName | quote }}
{{- end }}
