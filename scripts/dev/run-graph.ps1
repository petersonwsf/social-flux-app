# Roda o social_graph_service na sua máquina usando as MESMAS credenciais do .env dos containers
# (banco `social_graph` na mesma instância PostgreSQL, usuário/senha do authentication_service).
# Uso (na raiz):  powershell -ExecutionPolicy Bypass -File scripts/dev/run-graph.ps1
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
. "$PSScriptRoot\load-env.ps1"
Import-DotEnv "$root\.env"

$pgPort    = Get-EnvOr 'POSTGRES_PORT' '5432'
$env:GRAPH_DB_URL = "jdbc:postgresql://localhost:$pgPort/" + (Get-EnvOr 'GRAPH_DB_NAME' 'social_graph')
# GRAPH_DB_USER/GRAPH_DB_PASSWORD, se ausentes, caem em IDENTITY_DB_USER/IDENTITY_DB_PASSWORD (do .env)
$env:AUTH_JWKS_URI = 'http://localhost:8081/.well-known/jwks.json'      # chave PÚBLICA do authentication_service
$env:RABBITMQ_HOST = 'localhost'; $env:RABBITMQ_PORT = (Get-EnvOr 'RABBITMQ_PORT' '5672')
# RABBITMQ_USER / RABBITMQ_PASSWORD já vêm do .env

Write-Host "social_graph_service -> $($env:GRAPH_DB_URL) como '$((Get-EnvOr 'GRAPH_DB_USER' (Get-EnvOr 'IDENTITY_DB_USER' 'social_graph')))'; JWKS: $($env:AUTH_JWKS_URI); broker: $($env:RABBITMQ_HOST):$($env:RABBITMQ_PORT)"
Set-Location "$root\social_graph_service"
# Instala a biblioteca compartilhada de eventos (libs/socialflux-events) no repositório Maven local.
mvn -q -f "$root\libs\socialflux-events\pom.xml" -DskipTests install
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
mvn -q -f "$root\libs\socialflux-audit\pom.xml" -DskipTests install
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
mvn spring-boot:run
