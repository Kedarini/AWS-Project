resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.1"

  set = [
    { name = "dex.enabled", value = "false" },
    { name = "notifications.enabled", value = "false" },
  ]

  depends_on = [module.eks, helm_release.lbc]
}
