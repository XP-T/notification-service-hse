resource "helm_release" "base" {
  name             = "istio-base"
  repository       = "https://blob.istio.io/istio-release/charts"
  chart            = "base"
  version          = "1.32.1"
  namespace        = "istio-system"
  create_namespace = true
  values           = [yamlencode({ defaultRevision = "default" })]
}

resource "helm_release" "istiod" {
  name             = "istiod"
  repository       = "https://blob.istio.io/istio-release/charts"
  chart            = "istiod"
  version          = "1.32.1"
  namespace        = "istio-system"
  create_namespace = true
  values           = [file(var.istiod_values_file)]
  depends_on       = [helm_release.base]
}

resource "helm_release" "gateway" {
  name             = "istio-ingressgateway"
  repository       = "https://blob.istio.io/istio-release/charts"
  chart            = "gateway"
  version          = "1.32.1"
  namespace        = "istio-ingress"
  create_namespace = true
  values = [
    file(var.gateway_values_file),
    yamlencode({ service = { loadBalancerIP = var.gateway_ip } })
  ]
  depends_on = [helm_release.istiod]
}

resource "helm_release" "monitoring" {
  name             = "monitoring"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "96.2.1"
  namespace        = "monitoring"
  create_namespace = true
  values           = [file(var.monitoring_values_file)]
}
