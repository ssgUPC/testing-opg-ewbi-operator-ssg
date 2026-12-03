apiVersion: opg.ewbi.katalis.com/v1beta1
kind: Federation
metadata:
  name: "fed-${FED_ID}"
  namespace: guest
  labels:
    opg.ewbi.katalis.com/id: "fed-${FED_UUID}"
spec:
  federationData:
    relationType: GUEST
    technologyType: REST
    origOPFederationId: "${FED_ID}"
    origOPCountryCode: "DE"
    initialDate: "${INITIAL_DATE}"
    # Public sample values from upstream config/samples/rest/federation.yaml.
    clientId: 4acde22c-d245-480d-b01e-24e38e01806d
    clientSecret: 4rr55445-d245-480d-b01e-24e38e01806d
    restOptions:
      tokenUrl: "http://${HOST_IP}:${HOST_NODEPORT}"
      partnerStatusLink: "http://${GUEST_IP}:${GUEST_NODEPORT}"
