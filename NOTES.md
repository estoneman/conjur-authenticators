NOTES:
1. Get the application URLs. These should match the configured SSL values:
  - https://conjur.myorg.com


2. Configure Conjur Account

  To retrieve the credentials for the account created in Conjur at startup, "myorg",
  use the following commands:

      $ POD_NAME=$(k -n cyberark-conjur get pod -l app=conjur-oss,release=conjur-oss -o jsonpath={.items[0].metadata.name})
      # save output of this command to local file
      $ k -n cyberark-conjur exec $POD_NAME -c conjur-oss -- conjurctl role retrieve-key myorg:user:admin | tail -1

  Back up this key in a safe location.

3. Port Forward (in case of qemu2 driver in minikube)

  To be able to access the conjur service from the host machine as well as the
  conjur cli container, use the following commands:

      $ NODE_PORT=$(k -n cyberark-conjur get svc conjur-oss -o jsonpath='{.spec.ports[0].nodePort}')
      $ k -n cyberark-conjur port-forward svc/conjur-oss $NODE_PORT:443

4. Connect to Conjur

  Start a container with Conjur CLI and authenticate with the new user:

      podman run --rm -it -v ./authn-k8s/mnt:/mnt --network host --add-host conjur.myorg.com:host-gateway --entrypoint bash cyberark/conjur-cli:9
      conjur init oss -u https://conjur.myorg.com:$NODE_PORT -a "myorg" --self-signed

      # API key here is the key that creation of the account provided you in step #2
      conjur login -i admin -p <API_KEY>

      # Check that you are identified as the admin user
      conjur whoami
