// Runs on every Jenkins start (mounted into $JENKINS_HOME/init.groovy.d).
// 1. Creates the admin user (password from JENKINS_ADMIN_PASSWORD) and
//    turns on login-required security, replacing the setup wizard.
// 2. Creates/updates the "miniproject-pipeline" job from /project/Jenkinsfile,
//    so the job always runs the Jenkinsfile that's in this project.
import jenkins.model.Jenkins
import hudson.security.HudsonPrivateSecurityRealm
import hudson.security.FullControlOnceLoggedInAuthorizationStrategy
import org.jenkinsci.plugins.workflow.job.WorkflowJob
import org.jenkinsci.plugins.workflow.cps.CpsFlowDefinition

def jenkins = Jenkins.get()
def adminUser = System.getenv('JENKINS_ADMIN_USER') ?: 'admin'
def adminPass = System.getenv('JENKINS_ADMIN_PASSWORD')

if (!(jenkins.securityRealm instanceof HudsonPrivateSecurityRealm) && adminPass) {
    def realm = new HudsonPrivateSecurityRealm(false)
    realm.createAccount(adminUser, adminPass)
    jenkins.securityRealm = realm
    def strategy = new FullControlOnceLoggedInAuthorizationStrategy()
    strategy.allowAnonymousRead = false
    jenkins.authorizationStrategy = strategy
    jenkins.save()
    println "[init] Created admin user '${adminUser}'"
}

def jenkinsfile = new File('/project/Jenkinsfile')
if (jenkinsfile.exists()) {
    def job = jenkins.getItem('miniproject-pipeline')
    if (job == null) {
        job = jenkins.createProject(WorkflowJob, 'miniproject-pipeline')
    }
    job.description = 'DevOps mini project: test -> build -> load into kind -> deploy app -> deploy Prometheus/Alertmanager/Grafana -> smoke test'
    job.definition = new CpsFlowDefinition(jenkinsfile.text, true)
    job.save()
    println "[init] miniproject-pipeline job synced from /project/Jenkinsfile"
}
