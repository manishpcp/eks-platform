#!/bin/bash
set -e

echo "Running scale test..."

# Get service URL
SERVICE_HOST=$(kubectl get ingress -n app -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}')
echo "Service URL: ${SERVICE_HOST}"

# Install hey if not present
if ! command -v hey &> /dev/null; then
    echo "Installing hey for load testing..."
    go install github.com/rakyll/hey@latest
fi

# Generate load to trigger HPA
echo "Generating load to trigger pod scaling..."
hey -z 5m -c 50 -q 20 http://${SERVICE_HOST}/items/ || true

echo "Check HPA status:"
kubectl get hpa -n app

echo "Check pod scaling:"
kubectl get pods -n app -w --timeout=60s &
sleep 5
pkill -f "kubectl get pods"