REGION     ?= eu-north-1
CLUSTER    ?= k8s-homelab
TF_DIR     ?= terraform
KUBECONFIG ?= $(HOME)/.kube/config-aws

.DEFAULT_GOAL := help
.PHONY: help init plan up kubeconfig nodes down check

help: ## list commands
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-12s %s\n", $$1, $$2}'

init: ## terraform init
	terraform -chdir=$(TF_DIR) init

plan: ## terraform plan
	terraform -chdir=$(TF_DIR) plan

up: init ## create VPC + EKS and configure kubectl (about 15-20 min)
	terraform -chdir=$(TF_DIR) apply $(TF_FLAGS)
	$(MAKE) kubeconfig
	$(MAKE) nodes

kubeconfig: ## generate kubeconfig in ~/.kube/config-aws
	@mkdir -p $(dir $(KUBECONFIG))
	aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER) --kubeconfig $(KUBECONFIG)
	@echo "Set in your terminal: export KUBECONFIG=$(KUBECONFIG)"

nodes: ## show nodes and pods
	KUBECONFIG=$(KUBECONFIG) kubectl get nodes -o wide
	KUBECONFIG=$(KUBECONFIG) kubectl get pods -A

down: ## delete Ingresses/LoadBalancers from the cluster, then terraform destroy
	-@KUBECONFIG=$(KUBECONFIG) kubectl delete ingress -A --all --timeout=60s
	-@KUBECONFIG=$(KUBECONFIG) kubectl get svc -A --no-headers 2>/dev/null \
	  | awk '$$3=="LoadBalancer" {print $$1, $$2}' \
	  | while read ns name; do KUBECONFIG=$(KUBECONFIG) kubectl delete svc -n $$ns $$name --timeout=60s; done
	-@sleep 20
	terraform -chdir=$(TF_DIR) destroy $(TF_FLAGS)
	$(MAKE) check

check: ## check that nothing is left running and billing
	@echo "== EKS clusters:";     aws eks list-clusters --region $(REGION) --query "clusters" --output text
	@echo "== NAT gateways:";     aws ec2 describe-nat-gateways --region $(REGION) --filter Name=state,Values=available,pending --query "NatGateways[].NatGatewayId" --output text
	@echo "== Load balancers:";   aws elbv2 describe-load-balancers --region $(REGION) --query "LoadBalancers[].LoadBalancerArn" --output text
	@echo "== Elastic IPs:";      aws ec2 describe-addresses --region $(REGION) --query "Addresses[].PublicIp" --output text
	@echo "== EBS volumes:";      aws ec2 describe-volumes --region $(REGION) --query "Volumes[].[VolumeId,State]" --output text
	@echo "(empty results = clean; the 2 old volumes belong to the Linux CLI and Docker-Host instances)"
