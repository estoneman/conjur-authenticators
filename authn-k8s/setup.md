# Setup Document
This document will contain instructions to perform the following:

* Enable the authn-k8s authenticator in Conjur
* Enable applications to authenticate to Conjur via authn-k8s authenticator
* Enable applications to retrieve their secrets from Conjur

## Enable the Kubernetes Authenticator in Conjur
### Prerequisites
The `authn-k8s` authenticator will need to be installed in your Conjur instance
before this step can be performed

I elected to pull the Conjur CLI container image and perform the necessary
Conjur admin work within the container itself.

    # start the container
    $ podman run --rm -it -v ./authn-k8s/mnt:/mnt:U --network host \
        --add-host conjur.myorg.com:host-gateway --entrypoint bash \
        cyberark/conjur-cli:9

I am bind mounting a directory structure that contains all the policy necessary
to make this Kubernetes-Conjur integration work. The `--network host` option is
not important here, this is necessary for Conjur CLI to connect to my local
conjur service running in a Qemu VM on my personal laptop. The `--add-host
conjur.myorg.com` option is not important here, it is for adding the hostname of
my local lab conjur service to `/etc/hosts` inside the container as DNS resolution
will not work.

Once inside the container, run the following commands to login to the conjur
service as an admin:

    (podman) $ conjur init oss -u https://conjur.myorg.com -a "myorg" --self-signed

    # API key here is the key that creation of the account provided you in step #2
    (podman) $ conjur login -i admin -p <API_KEY>

    # Check that you are identified as the admin user
    (podman) $ conjur whoami

    # I've also created a helper script that logs you in more conveniently
    (podman) $ bash /mnt/scripts/conjur-login.sh

The hostname for my conjur service is `conjur.myorg.com`, yours will probably
be different. The Conjur account I am using is `myorg`, yours will probably be
different. The user I am logging as is `admin`, yours may be different.

Now that you are logged in as an admin, you can enable a new cluster's
Kubernetes authenticator webservice. See `authn-k8s/mnt/policy/webservices`
folder for examples. Now, load the policy in your Conjur container (or CLI on
your desktop/personal system). I am loading one called `minikube`.

    (podman) $ conjur policy load -b root -f /mnt/policy/webservices/minikube.yml
    # Example output (don't pay attention to the version number here)
    {
      "created_roles": {},
      "version": 7
    }

Verify the policy was loaded

    (podman) $ conjur list -k policy -s minikube
    # Example output
    [
      "myorg:policy:conjur/authn-k8s/minikube"
    ]

This will create a collection of resources in Conjur

    (podman) $ conjur list -s minikube
    # Example output
    [
      "myorg:group:conjur/authn-k8s/minikube/consumers",
      "myorg:policy:conjur/authn-k8s/minikube",
      "myorg:variable:conjur/authn-k8s/minikube/ca/cert",
      "myorg:variable:conjur/authn-k8s/minikube/ca/key",
      "myorg:variable:conjur/authn-k8s/minikube/kubernetes/api-url",
      "myorg:variable:conjur/authn-k8s/minikube/kubernetes/ca-cert",
      "myorg:variable:conjur/authn-k8s/minikube/kubernetes/service-account-token",
      "myorg:webservice:conjur/authn-k8s/minikube"
    ]

My Conjur installation lives in Kubernetes, so I need to prepare the details
that are needed for applications to connect to Conjur. Essentially, a ConfigMap
gets created and when an application wants to access the newly created
webservice (from above), they simply need to copy the contents of this ConfigMap
to their own application namespace under the name `conjur-connect`. See
`authn-k8s/authenticator-setup.sh` for the commands that are necessary here.
What I did:

    $ ./authn-k8s/authenticator-setup.sh
    # Example output
    NAME: minikube-authenticator-setup
    LAST DEPLOYED: Mon Apr  6 16:10:33 2026
    NAMESPACE: cyberark-conjur
    STATUS: deployed
    REVISION: 1
    DESCRIPTION: Install complete
    NOTES:
    The Conjur/Authenticator Namespace preparation is complete.
    The following have been deployed:
    - Golden ConfigMap
    - Authenticator ClusterRole
    - Authenticator ServiceAccount

We now move back into the Podman container where my instance of the Conjur CLI
is running to configure the Certificate Authority (CA) of the newly created
webservice, `minikube`. However, if your Conjur CLI container does not have
`openssl` (mine didn't), perform the following commands in your host system and
save to a location within the bind mount we added to the container before:

    $ SERVICE_ID=minikube
    $ CONJUR_ACCOUNT=myorg
    $ CONFIG="
        > [ req ]
        > distinguished_name = dn
        > x509_extensions = v3_ca
        > [ dn ]
        > [ v3_ca ]
        > basicConstraints = critical,CA:TRUE
        > keyUsage = critical,keyCertSign
        > subjectKeyIdentifier   = hash
        > authorityKeyIdentifier = keyid:always,issuer:always
        > "
    $ openssl genrsa -out authn-k8s/mnt/ca/ca.key 2048
    $ openssl req -x509 -new -nodes -key ca.key -sha1 -days 3650 -set_serial 0x0 \
          -out authn-k8s/mnt/ca/ca.cert \
          -subj "/CN=conjur.authn-k8s.$SERVICE_ID/OU=Conjur Kubernetes CA/O=$CONJUR_ACCOUNT" \
          -config <(echo "$CONFIG")

Now, I can go into my container since the relevant CA files have been created:

    (podman) $ SERVICE_ID='minikube'
    (podman) $ conjur variable set -i conjur/authn-k8s/$SERVICE_ID/ca/key -v "$(cat /mnt/ca/ca.key)"
    (podman) $ conjur variable set -i conjur/authn-k8s/$SERVICE_ID/ca/cert -v "$(cat /mnt/ca/ca.cert)"

Finally, enable the `minikube` or whatever service ID you have, as a whitelisted
authenticator:

    $ K8S_NAMESPACE='cyberark-conjur'
    $ K8S_DEPLOYMENT='conjur-oss'
    $ SERVICE_ID='minikube'
    $ kubectl -n $K8S_NAMESPACE set env deployment/$K8S_DEPLOYMENT CONJUR_AUTHENTICATORS="authn,authn-k8s/$SERVICE_ID"

## Enable applications to authenticate to Conjur via authn-k8s authenticator
We need to prepare our application's namespace to contain the necessary details
to authenticate to Conjur. See `authn-k8s/namespace-prep.sh` for the commands
that are run as part of this process:

    $ authn-k8s/app-namespace-prep.sh
    # Example output
    NAME: namespace-prep
    LAST DEPLOYED: Tue Apr  7 14:10:21 2026
    NAMESPACE: my-app-namespace
    STATUS: deployed
    REVISION: 1
    DESCRIPTION: Install complete
    NOTES:
    The Application Namespace preparation is complete.
    The following have been deployed:
    - Conjur Connection Configmap
    - Authenticator Rolebinding
    serviceaccount/my-app-sa created

Now, the application needs to be created as a workload in Conjur and provided
access to authenticate to the `conjur/authn-k8s/minikube` authenticator via
cert-based authentication. However, there are different policies for different
setup methods supported by Conjur. Namely, they are: `Kubernetes Authenticator
Client`, `Secrets Provider for Kubernetes`, and `Use Secretless with Conjur Open
Source`. I will be showing the first two.

### Kubernetes Authenticator Client
In your Conjur CLI installation (again, mine is a podman container; yours may
not be), load the following policies:

    (podman) $ conjur policy load -b root \
                 -f /mnt/policy/apps/my-app/k8s-authenticator-client/minikube.yml
    # Example output
    {
      "created_roles": {
        "myorg:host:my-app": {
          "id": "myorg:host:my-app",
          "api_key": "<host-api-key-here>"
        }
      },
      "version": 19
    }

    (podman) $ conjur policy load -b root -f /mnt/policy/apps/my-app/secrets.yaml
    # Example output
    Loaded policy 'root'
    {
      "created_roles": {},
      "version": 23
    }

To validate that the workload now has access to fetch the secrets, issue the
following command and you should see your workload's identity present (e.g.,
`host/my-app`).
    (podman) $ conjur resource permitted-roles \
                 variable:my-app-secrets/username execute
    # Example outp# Example output
    [
      "myorg:group:my-app-secrets/consumers",
      "myorg:user:admin",
      "myorg:host:my-app",
      "myorg:policy:my-app-secrets"
    ]

#### Secret Retrieval
Create the application deployment manifest with:

    $ kubectl create -f authn-k8s/my-app/deployment-authn-k8s-client.yaml

### Secrets Provider for Kubernetes
In your Conjur CLI installation, load the following policies:

    (podman) $ conjur policy load -b root \
                 -f /mnt/policy/apps/my-app/cyberark-secrets-provider-for-k8s/minikube.yml
    # Example output
    {
      "created_roles": {
        "myorg:host:my-app": {
          "id": "myorg:host:my-app",
          "api_key": "<host-api-key-here>"
        }
      },
      "version": 19
    }

    (podman) $ conjur policy load -b root -f /mnt/policy/apps/my-app/secrets.yaml
    # Example output
    Loaded policy 'root'
    {
      "created_roles": {},
      "version": 23
    }

    # set the values
    (podman) $ conjur variable set -i my-app-secrets/username -v "username"
    (podman) $ conjur variable set -i my-app-secrets/password -v "$up3rsEcre7"

To validate that the workload now has access to fetch the secrets, issue the
following command and you should see your workload's identity present (e.g.,
`host/my-app`).
    (podman) $ conjur resource permitted-roles \
                 variable:my-app-secrets/username execute
    # Example outp# Example output
    [
      "myorg:group:my-app-secrets/consumers",
      "myorg:user:admin",
      "myorg:host:my-app",
      "myorg:policy:my-app-secrets"
    ]

#### Secret Retrieval
This setup is slighlty more involved but it allows the application to be able to
read the secrets immediately upon startup due to the
`cyberark-secrets-provider-for-k8s` sidecar container performing the request
itself. To that end, the file located at `authn-k8s/my-app/rbac.yaml` provides a
k8s `Role` and `RoleBinding` which give the application's service account (e.g.,
`my-app-sa`) the privilege to read and modify secrets within its namespace. This
is exactly what the sidecar container `cyberark-secrets-provider-for-k8s` does.
It handles the authentication to the Conjur appliance as well as secret
population. The destination of the secrets is defined by the application team in
a k8s `Secret`. See `authn-k8s/my-app/secrets.yaml` for an example. To make all
this work load the following files into the application namespace:

    $ kubectl create -f authn-k8s/my-app/rbac.yaml
    $ kubectl create -f authn-k8s/my-app/secrets.yaml
    $ kubectl create -f authn-k8s/my-app/deployment-authn-k8s-client.yaml

## Caveats
This was tested in a local lab environment, not in a live CyberArk PAM
installation. Only Conjur OSS was utilized in this lab.
