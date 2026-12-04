// Jenkinsfile for the DevOps mini project (CI/CD -> Kubernetes -> Monitoring).
//
// Runs in the Jenkins container created by jenkins/setup-jenkins.ps1:
//   - /var/run/docker.sock mounted, so Jenkins can build and save images
//   - kubectl installed, with a kubeconfig that reaches the kind control
//     plane over the "kind" Docker network
//   - this project folder mounted at /project
pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
    }

    environment {
        IMAGE_NAME = "miniproject-app"
        IMAGE_TAG  = "build-${env.BUILD_NUMBER}"
        NAMESPACE  = "miniproject"
        PROJECT    = "/project"
        PYTHONDONTWRITEBYTECODE = "1"
    }

    stages {
        stage('Install & Unit Test') {
            steps {
                sh '''
                    export PATH=$PATH:$HOME/.local/bin
                    cd ${PROJECT}/app
                    pip install -r requirements.txt --break-system-packages --quiet
                    echo "--- flake8 ---"
                    flake8 . --max-line-length=120 --exclude=__pycache__
                    echo "--- pytest ---"
                    pytest -v -p no:cacheprovider
                '''
            }
        }

        stage('Build Docker Image') {
            steps {
                sh '''
                    cd ${PROJECT}
                    docker build -t ${IMAGE_NAME}:${IMAGE_TAG} --build-arg APP_VERSION=${IMAGE_TAG} .
                    docker image ls ${IMAGE_NAME}
                '''
            }
        }

        stage('Load Image into Cluster') {
            // kind nodes are containers with their own containerd image store;
            // they can't see the host's Docker images, so copy the image into
            // every node (node name == node container name in kind).
            steps {
                sh '''
                    docker save ${IMAGE_NAME}:${IMAGE_TAG} -o /tmp/${IMAGE_NAME}.tar
                    for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
                        echo "Loading ${IMAGE_NAME}:${IMAGE_TAG} into ${node}"
                        docker cp /tmp/${IMAGE_NAME}.tar ${node}:/${IMAGE_NAME}.tar
                        docker exec ${node} ctr --namespace k8s.io images import /${IMAGE_NAME}.tar
                        docker exec ${node} rm -f /${IMAGE_NAME}.tar
                    done
                    rm -f /tmp/${IMAGE_NAME}.tar

                    # Monitoring images: the kind registry mirror is unreliable, so
                    # pull them on the host and side-load them if a node lacks them.
                    for img in prom/prometheus:v2.55.1 prom/alertmanager:v0.27.0 grafana/grafana:11.3.1; do
                        # worker nodes only: the control plane is tainted and never runs these pods
                        for node in $(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}'); do
                            if ! docker exec ${node} crictl inspecti docker.io/${img} > /dev/null 2>&1; then
                                echo "Side-loading ${img} into ${node}"
                                docker image inspect ${img} > /dev/null 2>&1 || docker pull -q ${img}
                                docker save ${img} -o /tmp/mon.tar
                                docker cp /tmp/mon.tar ${node}:/mon.tar
                                docker exec ${node} ctr --namespace k8s.io images import /mon.tar
                                docker exec ${node} rm -f /mon.tar
                                rm -f /tmp/mon.tar
                            else
                                echo "${img} already present on ${node}"
                            fi
                        done
                    done
                '''
            }
        }

        stage('Deploy App to Kubernetes') {
            steps {
                sh '''
                    kubectl apply -f ${PROJECT}/k8s/namespace.yaml
                    # Pin this build's image tag in the manifest before applying,
                    # so re-applying never rolls the app back to ":latest".
                    sed "s|image: ${IMAGE_NAME}:latest|image: ${IMAGE_NAME}:${IMAGE_TAG}|" \
                        ${PROJECT}/k8s/deployment.yaml | kubectl apply -f -
                    kubectl apply -f ${PROJECT}/k8s/service.yaml
                    kubectl rollout status deployment/miniproject-app -n ${NAMESPACE} --timeout=300s
                '''
            }
        }

        stage('Deploy Monitoring Stack') {
            steps {
                sh '''
                    kubectl apply -f ${PROJECT}/monitoring/prometheus/rbac.yaml
                    kubectl apply -f ${PROJECT}/monitoring/prometheus/configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/prometheus/rules-configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/prometheus/deployment.yaml
                    kubectl apply -f ${PROJECT}/monitoring/prometheus/service.yaml

                    kubectl apply -f ${PROJECT}/monitoring/alertmanager/configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/alertmanager/deployment.yaml
                    kubectl apply -f ${PROJECT}/monitoring/alertmanager/service.yaml

                    kubectl apply -f ${PROJECT}/monitoring/grafana/datasource-configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/grafana/dashboard-provider-configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/grafana/dashboard-configmap.yaml
                    kubectl apply -f ${PROJECT}/monitoring/grafana/deployment.yaml
                    kubectl apply -f ${PROJECT}/monitoring/grafana/service.yaml

                    kubectl rollout status deployment/prometheus -n ${NAMESPACE} --timeout=300s
                    kubectl rollout status deployment/alertmanager -n ${NAMESPACE} --timeout=300s
                    kubectl rollout status deployment/grafana -n ${NAMESPACE} --timeout=300s
                '''
            }
        }

        stage('Smoke Test') {
            steps {
                sh '''
                    kubectl get all -n ${NAMESPACE}
                    echo "--- Calling the app through its Service (cluster DNS) ---"
                    kubectl exec -n ${NAMESPACE} deploy/miniproject-app -- \
                        python -c "import urllib.request as u; print(u.urlopen('http://miniproject-service/health').read().decode())"
                    echo "--- Checking Prometheus is healthy ---"
                    kubectl exec -n ${NAMESPACE} deploy/prometheus -- wget -qO- http://localhost:9090/-/healthy
                '''
            }
        }
    }

    post {
        success {
            echo "Pipeline succeeded: ${IMAGE_NAME}:${IMAGE_TAG} deployed to namespace ${NAMESPACE}, monitoring stack is up."
        }
        failure {
            echo "Pipeline failed - check the stage logs above."
        }
    }
}
