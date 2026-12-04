<#
  One-shot setup of the Jenkins container for the DevOps mini project.

  Run from the project root (the folder containing Jenkinsfile):
      powershell -ExecutionPolicy Bypass -File .\jenkins\setup-jenkins.ps1

  Prerequisites: Docker Desktop running with Kubernetes enabled (kind, 3 nodes).

  What it does:
    1. Starts jenkins/jenkins:lts-jdk17 as "jenkins-miniproject" on
       http://localhost:8091, attached to the "kind" Docker network so it can
       reach the Kubernetes API at desktop-control-plane:6443.
    2. Installs Docker CLI, kubectl, python3/pip inside it.
    3. Installs the Pipeline, Stage View and Timestamper plugins.
    4. Copies in a kubeconfig whose server points at the control-plane
       container instead of 127.0.0.1 (which means "this container" inside
       Jenkins, not your PC).
    5. Restarts Jenkins; the init script in jenkins/init.groovy.d creates the
       admin user and the "miniproject-pipeline" job from ./Jenkinsfile.
#>
param(
    [string]$ContainerName = "jenkins-miniproject",
    [int]$Port = 8091,
    [string]$AdminUser = "admin",
    [string]$AdminPassword = "admin",
    [string]$KubectlVersion = "v1.36.1",
    [string]$KubeContext = "docker-desktop"
)
# "Continue", not "Stop": docker/apt write progress to stderr, which Windows
# PowerShell 5.1 would otherwise treat as a fatal error. Failures are caught
# through exit codes in Invoke-Step instead.
$ErrorActionPreference = "Continue"
$ProjectDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

function Invoke-Step([string]$Title, [scriptblock]$Body) {
    Write-Host "`n==> $Title" -ForegroundColor Cyan
    & $Body
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { throw "Step failed: $Title (exit $LASTEXITCODE)" }
}

Invoke-Step "Checking the kind network exists (is Kubernetes enabled?)" {
    docker network inspect kind --format "{{.Name}}" | Out-Null
}

$existing = docker ps -a --filter "name=^$ContainerName$" --format "{{.Names}}"
if ($existing) {
    Invoke-Step "Removing old $ContainerName container (the jenkins volume is kept)" {
        docker rm -f $ContainerName | Out-Null
    }
}

Invoke-Step "Starting $ContainerName on http://localhost:$Port" {
    docker run -d --name $ContainerName `
        --network kind `
        -p "127.0.0.1:${Port}:8080" `
        -v jenkins_miniproject_home:/var/jenkins_home `
        -v /var/run/docker.sock:/var/run/docker.sock `
        -v "${ProjectDir}:/project" `
        -v "${ProjectDir}\jenkins\init.groovy.d:/var/jenkins_home/init.groovy.d:ro" `
        -e "JAVA_OPTS=-Djenkins.install.runSetupWizard=false" `
        -e "JENKINS_ADMIN_USER=$AdminUser" `
        -e "JENKINS_ADMIN_PASSWORD=$AdminPassword" `
        jenkins/jenkins:lts-jdk17 | Out-Null
}

Invoke-Step "Installing Docker CLI, curl, python3-pip" {
    docker exec -u root $ContainerName bash -c "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io curl python3-pip > /dev/null"
}

Invoke-Step "Installing kubectl $KubectlVersion" {
    docker exec -u root $ContainerName bash -c "curl -sSLo /usr/local/bin/kubectl https://dl.k8s.io/release/$KubectlVersion/bin/linux/amd64/kubectl && chmod +x /usr/local/bin/kubectl"
}

Invoke-Step "Allowing the jenkins user to use the Docker socket" {
    docker exec -u root $ContainerName chmod 666 /var/run/docker.sock
}

Invoke-Step "Installing Jenkins plugins (Pipeline, Stage View, Timestamper)" {
    docker exec $ContainerName jenkins-plugin-cli --plugin-download-directory /var/jenkins_home/plugins `
        --plugins workflow-aggregator pipeline-stage-view timestamper
}

Invoke-Step "Giving Jenkins a kubeconfig that points at desktop-control-plane:6443" {
    $tmp = Join-Path $env:TEMP "jenkins-kubeconfig-$PID"
    try {
        $raw = kubectl config view --raw --minify --context $KubeContext
        if ($LASTEXITCODE -ne 0) { throw "kubectl context '$KubeContext' not found" }
        $internal = ($raw -join "`n") -replace 'server: https://127\.0\.0\.1:\d+', 'server: https://desktop-control-plane:6443'
        [IO.File]::WriteAllText($tmp, $internal + "`n")
        docker exec $ContainerName mkdir -p /var/jenkins_home/.kube
        docker cp $tmp "${ContainerName}:/var/jenkins_home/.kube/config"
        docker exec -u root $ContainerName bash -c "chown -R jenkins:jenkins /var/jenkins_home/.kube && chmod 600 /var/jenkins_home/.kube/config"
    } finally {
        Remove-Item $tmp -ErrorAction SilentlyContinue
    }
}

Invoke-Step "Checking Jenkins can reach the cluster" {
    docker exec $ContainerName kubectl get nodes
}

Invoke-Step "Restarting Jenkins to load plugins, admin user and job" {
    docker restart $ContainerName | Out-Null
}

Write-Host "`nWaiting for Jenkins to come up..." -NoNewline
for ($i = 0; $i -lt 60; $i++) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:$Port/login" -TimeoutSec 5
        if ($r.StatusCode -eq 200) { break }
    } catch { }
    Start-Sleep -Seconds 3
    Write-Host "." -NoNewline
}
# docker.sock permissions can be reset when the container restarts
docker exec -u root $ContainerName chmod 666 /var/run/docker.sock

Write-Host "`n`nJenkins is ready: http://localhost:$Port  (login: $AdminUser / $AdminPassword)" -ForegroundColor Green
Write-Host "Open the 'miniproject-pipeline' job and click 'Build Now'."
