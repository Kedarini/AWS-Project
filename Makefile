REGION         ?= eu-north-1
CLUSTER        ?= k8s-homelab
TF             ?= tofu
TF_DIR         ?= terraform
AWS_KUBECONFIG ?= $(HOME)/.kube/config-aws

KUBECTL := KUBECONFIG=$(AWS_KUBECONFIG) kubectl

.DEFAULT_GOAL := help
.PHONY: help init plan up kubeconfig bootstrap nodes demo argocd-pass argocd-ui down check

help: ## list commands
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-12s %s\n", $$1, $$2}'

init: ## tofu init
	$(TF) -chdir=$(TF_DIR) init

plan: ## tofu plan
	$(TF) -chdir=$(TF_DIR) plan

up: init ## create VPC + EKS + addons, register Argo CD root app (about 15-20 min)
	$(TF) -chdir=$(TF_DIR) apply $(TF_FLAGS)
	$(MAKE) kubeconfig
	$(MAKE) bootstrap
	$(MAKE) nodes

kubeconfig: ## generate kubeconfig in ~/.kube/config-aws
	@mkdir -p $(dir $(AWS_KUBECONFIG))
	aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER) --kubeconfig $(AWS_KUBECONFIG)
	@echo "Set in your terminal: export KUBECONFIG=$(AWS_KUBECONFIG)"

bootstrap: ## register the root Argo CD app (GitOps takes over from here)
	$(KUBECTL) apply -f gitops/root.yaml

nodes: ## show nodes and pods
	$(KUBECTL) get nodes -o wide
	$(KUBECTL) get pods -A

demo: ## wait until the demo ingress (ALB) answers on /app1 and /app2
	@HOST=""; until [ -n "$$HOST" ]; do \
	  HOST=$$($(KUBECTL) get ingress demo -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null); sleep 5; \
	done; \
	echo "URL: http://$$HOST"; \
	until curl -s --max-time 5 "http://$$HOST/app1" | grep -q app1 && curl -s --max-time 5 "http://$$HOST/app2" | grep -q app2; do sleep 10; done; \
	echo "both apps answer"

argocd-pass: ## print the initial Argo CD admin password
	@$(KUBECTL) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

argocd-ui: ## Argo CD UI on https://localhost:8080 (Ctrl+C to stop)
	$(KUBECTL) -n argocd port-forward svc/argocd-server 8080:443

down: ## stop Argo CD, delete Ingresses/LoadBalancers, then tofu destroy
	-@$(KUBECTL) -n argocd scale statefulset argocd-application-controller --replicas=0
	-@$(KUBECTL) delete ingress -A --all --timeout=120s
	-@$(KUBECTL) get svc -A --no-headers 2>/dev/null \
	  | awk '$$3=="LoadBalancer" {print $$1, $$2}' \
	  | while read ns name; do $(KUBECTL) delete svc -n $$ns $$name --timeout=120s; done
	-@sleep 20
	$(TF) -chdir=$(TF_DIR) destroy -auto-approve $(TF_FLAGS)
	$(MAKE) check

check: ## check that nothing is left running and billing
	@echo "== EKS clusters:";     aws eks list-clusters --region $(REGION) --query "clusters" --output text
	@echo "== NAT gateways:";     aws ec2 describe-nat-gateways --region $(REGION) --filter Name=state,Values=available,pending --query "NatGateways[].NatGatewayId" --output text
	@echo "== Load balancers:";   aws elbv2 describe-load-balancers --region $(REGION) --query "LoadBalancers[].LoadBalancerArn" --output text
	@echo "== Elastic IPs:";      aws ec2 describe-addresses --region $(REGION) --query "Addresses[].PublicIp" --output text
	@echo "== EBS volumes:";      aws ec2 describe-volumes --region $(REGION) --query "Volumes[].[VolumeId,State]" --output text
	@echo "(empty results = clean; the 2 old volumes belong to the Linux CLI and Docker-Host instances)"
