REGION         ?= eu-north-1
CLUSTER        ?= k8s-homelab
TF             ?= tofu
TF_DIR         ?= terraform
AWS_KUBECONFIG ?= $(HOME)/.kube/config-aws

KUBECTL := KUBECONFIG=$(AWS_KUBECONFIG) kubectl

.DEFAULT_GOAL := help
.PHONY: help init plan up kubeconfig nodes test test-clean down check

help: ## list commands
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-12s %s\n", $$1, $$2}'

init: ## tofu init
	$(TF) -chdir=$(TF_DIR) init

plan: ## tofu plan
	$(TF) -chdir=$(TF_DIR) plan

up: init ## create VPC + EKS and configure kubectl (about 15-20 min)
	$(TF) -chdir=$(TF_DIR) apply $(TF_FLAGS)
	$(MAKE) kubeconfig
	$(MAKE) nodes

kubeconfig: ## generate kubeconfig in ~/.kube/config-aws
	@mkdir -p $(dir $(AWS_KUBECONFIG))
	aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER) --kubeconfig $(AWS_KUBECONFIG)
	@echo "Set in your terminal: export KUBECONFIG=$(AWS_KUBECONFIG)"

nodes: ## show nodes and pods
	$(KUBECTL) get nodes -o wide
	$(KUBECTL) get pods -A

test: ## deploy the nginx test app and wait until the NLB answers 200
	$(KUBECTL) apply -f k8s/test-nginx.yaml
	@HOST=""; until [ -n "$$HOST" ]; do \
	  HOST=$$($(KUBECTL) get svc nginx-test -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); sleep 5; \
	done; \
	echo "URL: http://$$HOST"; \
	until curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$$HOST" | grep -q 200; do sleep 10; done; \
	echo "nginx answers 200"

test-clean: ## delete the test app (this also removes the NLB)
	-$(KUBECTL) delete -f k8s/test-nginx.yaml

test-ingress: ## deploy two apps behind one ALB and wait until both answer
	$(KUBECTL) apply -f k8s/test-ingress.yaml
	@HOST=""; until [ -n "$$HOST" ]; do \
	  HOST=$$($(KUBECTL) get ingress demo -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); sleep 5; \
	done; \
	echo "URL: http://$$HOST"; \
	until curl -s --max-time 5 "http://$$HOST/app1" | grep -q app1 && curl -s --max-time 5 "http://$$HOST/app2" | grep -q app2; do sleep 10; done; \
	echo "both apps answer"

bootstrap: ## register the root Argo CD app (GitOps takes over from here)
	$(KUBECTL) apply -f gitops/root.yaml

argocd-pass: ## print the initial Argo CD admin password
	@$(KUBECTL) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

argocd-ui: ## Argo CD UI on https://localhost:8080 (Ctrl+C to stop)
	$(KUBECTL) -n argocd port-forward svc/argocd-server 8080:443

down: ## delete Ingresses/LoadBalancers from the cluster, then tofu destroy
	-@$(KUBECTL) -n argocd scale statefulset argocd-application-controller --replicas=0
	-@$(KUBECTL) delete ingress -A --all --timeout=60s
	-@$(KUBECTL) get svc -A --no-headers 2>/dev/null \
	  | awk '$$3=="LoadBalancer" {print $$1, $$2}' \
	  | while read ns name; do $(KUBECTL) delete svc -n $$ns $$name --timeout=60s; done
	-@sleep 20
	$(TF) -chdir=$(TF_DIR) destroy $(TF_FLAGS)
	$(MAKE) check

check: ## check that nothing is left running and billing
	@echo "== EKS clusters:";     aws eks list-clusters --region $(REGION) --query "clusters" --output text
	@echo "== NAT gateways:";     aws ec2 describe-nat-gateways --region $(REGION) --filter Name=state,Values=available,pending --query "NatGateways[].NatGatewayId" --output text
	@echo "== Load balancers:";   aws elbv2 describe-load-balancers --region $(REGION) --query "LoadBalancers[].LoadBalancerArn" --output text
	@echo "== Elastic IPs:";      aws ec2 describe-addresses --region $(REGION) --query "Addresses[].PublicIp" --output text
	@echo "== EBS volumes:";      aws ec2 describe-volumes --region $(REGION) --query "Volumes[].[VolumeId,State]" --output text
	@echo "(empty results = clean; the 2 old volumes belong to the Linux CLI and Docker-Host instances)"
