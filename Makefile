TF := terraform -chdir=terraform

.PHONY: init plan up down ansible output kubectl-downstream kubectl-rancher

init:
	$(TF) init

plan:
	$(TF) plan

up: init
	$(TF) apply

down:
	$(TF) destroy

# Nur Ansible erneut ausführen (VMs existieren bereits)
ansible:
	cd ansible && ansible-galaxy collection install -r requirements.yml && ansible-playbook site.yml

output:
	$(TF) output

kubectl-downstream:
	@echo "export KUBECONFIG=$(CURDIR)/kubeconfig-controlplane.yaml"

kubectl-rancher:
	@echo "export KUBECONFIG=$(CURDIR)/kubeconfig-rancher.yaml"
