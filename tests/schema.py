#!/usr/bin/env python3
"""schema.py <chart>: does values.schema.json know every value of values.yaml?

Helm ignores a value that no template asks for, so a mistyped one does nothing and says
nothing: somebody believes that the network policy is on, and it is not. The schema is what
refuses it, as long as it knows every value and closes every group. Needs yq.
"""

import json
import pathlib
import subprocess
import sys

# Groups whose content is not ours to know.
OPEN = {
    "goscape.extraConfig",  # any setting of the server
    "global",  # Helm's
}
# What Kubernetes takes there is for Kubernetes to check.
OPEN_NAMES = {"resources", "affinity", "podSecurityContext", "containerSecurityContext", "valueFrom"}
# Not in values.yaml: Helm adds it when the chart is a part of another.
NOT_LISTED = {"global"}

chart = pathlib.Path(sys.argv[1])
schema = json.loads((chart / "values.schema.json").read_text())
values = json.loads(subprocess.check_output(["yq", "-o=json", ".", chart / "values.yaml"]))
wrong = []


def resolve(node):
    while "$ref" in node:
        node = schema["definitions"][node["$ref"].removeprefix("#/definitions/")]
    return node


def closed(path, node):
    """Every object in the schema says what may be in it, those in lists included."""
    node = resolve(node)
    name = path.rpartition(".")[2]
    if node.get("type") == "object" and not node.get("properties"):
        named = node.get("additionalProperties") not in (None, True)
        in_list = path.endswith("[]")
        if not (named or in_list or path in OPEN or name in OPEN_NAMES):
            wrong.append(f"{path} takes anything")
    elif node.get("type") == "object" and node.get("additionalProperties") is not False:
        wrong.append(f"{path} takes unknown values")
    if not node.keys() & {"type", "enum"}:
        wrong.append(f"{path} has no type")
    for key, child in node.get("properties", {}).items():
        closed(f"{path}.{key}".lstrip("."), child)
    if "items" in node:
        closed(f"{path}[]", node["items"])


def same(path, value, node):
    """The groups of values.yaml and of the schema have the same keys."""
    known = resolve(node).get("properties")
    if not known or not isinstance(value, dict):
        return
    for key in value.keys() | known.keys():
        name = f"{path}.{key}".lstrip(".")
        if key not in known:
            wrong.append(f"{name} is not in the schema")
        elif key not in value:
            if name not in NOT_LISTED:
                wrong.append(f"{name} is in the schema and not in values.yaml")
        else:
            same(name, value[key], known[key])


closed("", schema)
same("", values, schema)
if wrong:
    sys.exit("\n".join(sorted(wrong)))
print("ok: the schema knows every value")
