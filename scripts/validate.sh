#!/bin/bash
set -e

echo "==> Validating deployment..."

kubectl get nodes -o wide
echo ""
kubectl get pods -n app -o wide
echo ""
kubectl get svc -n app
echo ""
kubectl get ingress -n app
echo ""

ALB_DNS=$(kubectl get ingress app-ingress -n app \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)

if [ -z "${ALB_DNS}" ]; then
  echo "WARNING: ALB DNS not yet assigned. Check: kubectl describe ingress app-ingress -n app"
  exit 0
fi

echo "==> Testing health endpoint at http://${ALB_DNS}/health ..."
for attempt in $(seq 1 6); do
  STATUS=$(curl -s -o /dev/null -w "%{http_code}" "http://${ALB_DNS}/health" || true)
  if [ "${STATUS}" = "200" ]; then
    echo "    Health check passed (HTTP 200)"
    echo "    App URL: http://${ALB_DNS}/docs"
    exit 0
  fi
  echo "    Attempt ${attempt}/6 — HTTP ${STATUS}, retrying in 10s..."
  sleep 10
done

echo "ERROR: Health check failed after 6 attempts"
exit 1
