# Which objects in one recorded namespace the playground may not delete.
# Used by own_cleanup (lib/ownership_cleanup.sh) before deleting a namespace,
# because deleting a namespace deletes everything in it.
#
# Input (jq -s): every object in the namespace, each with "_res" set to its
#   resource type as kubectl api-resources -o name prints it.
# Args: $ns (the namespace), $managed (the managed-by label value),
#   $rels (array of the Helm release names recorded in $ns),
#   $recorded (array of every entry in the ownership record),
#   $uids (object: entry -> the uid recorded for it, from data.uids),
#   $need (array of resource types whose entries need a recorded uid).
# Output: "<resource>/<name>" for each object that is not allowed.
#
# Allowed (the exception list):
#   1. objects labelled app.kubernetes.io/managed-by=$managed, and objects
#      recorded by name as "<resource>/$ns/<name>" (policy-apply records the
#      reader's policy this way; the policy file carries no label). When the
#      record holds a uid for the entry, only the object with that uid is
#      allowed; for the types in $need (OWN_UID_REQUIRED) a uid is required
#   2. objects Kubernetes creates in every namespace: the ServiceAccount
#      "default" and the ConfigMap "kube-root-ca.crt"
#   3. Events (events, events.events.k8s.io): records Kubernetes writes about
#      other objects, never workloads
#   4. objects of a recorded Helm release: annotations meta.helm.sh/release-name
#      (a recorded release) and meta.helm.sh/release-namespace = $ns, and Helm's
#      own release Secrets (type helm.sh/release.v1, labels owner=helm and
#      name=<recorded release>)
#   5. objects whose ownerReferences point at an allowed object (the
#      ReplicaSets and Pods of an allowed Deployment), repeated until nothing
#      new is allowed
#   6. Endpoints named after an allowed Service (Kubernetes creates them for it)
#   7. the Lease "gateway-cp-leader", only when the Helm release "gateway" is
#      recorded in $ns: the gateway chart's controller takes this
#      leader-election Lease in its release namespace and gives it no labels,
#      annotations or owner. No other Lease is allowed.

def labelled: (.metadata.labels // {})["app.kubernetes.io/managed-by"] == $managed;

def recorded: "\(._res)/\($ns)/\(.metadata.name)" as $e
  | ._res as $r
  | any($recorded[]; . == $e)
    and (if $uids[$e] == null then (any($need[]; . == $r) | not) else $uids[$e] == .metadata.uid end);

def automatic:
  (._res == "serviceaccounts" and .metadata.name == "default")
  or (._res == "configmaps" and .metadata.name == "kube-root-ca.crt")
  or ._res == "events" or ._res == "events.events.k8s.io";

def gateway_leader:
  ._res == "leases.coordination.k8s.io" and .metadata.name == "gateway-cp-leader"
  and any($rels[]; . == "gateway");

def helm_owned:
  (.metadata.annotations // {}) as $a
  | (.metadata.labels // {}) as $l
  | ($a["meta.helm.sh/release-namespace"] == $ns
      and any($rels[]; . == $a["meta.helm.sh/release-name"]))
    or (._res == "secrets" and .type == "helm.sh/release.v1" and $l.owner == "helm"
      and any($rels[]; . == $l.name));

def is_ok($ok): .metadata.uid as $u | any($ok[]; . == $u);

def via_owner($ok; $items):
  ((.metadata.ownerReferences // []) | any(.[]; .uid as $u | any($ok[]; . == $u)))
  or (._res == "endpoints" and (.metadata.name as $n
      | any($items[]; ._res == "services" and .metadata.name == $n and is_ok($ok))));

def grow($items):
  . as $ok
  | ([$items[] | select(via_owner($ok; $items)) | .metadata.uid] + $ok | unique) as $next
  | if ($next | length) == ($ok | length) then $ok else ($next | grow($items)) end;

. as $items
| ([$items[] | select(labelled or recorded or automatic or helm_owned or gateway_leader) | .metadata.uid] | unique | grow($items)) as $ok
| $items[]
| select(is_ok($ok) | not)
| "\(._res)/\(.metadata.name)"
