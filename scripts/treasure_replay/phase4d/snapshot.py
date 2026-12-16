"""Rebuild the public prompt snapshot from versioned Swift source only."""
import json
from pathlib import Path
from textwrap import dedent

here = Path(__file__).resolve().parent
src = here.parents[2]/'Packages/MiniMateKit/Sources/MMMemory'
memory = (src/'MemoryMaintenance.swift').read_text()
treasure = (src/'TreasureFinalCollection.swift').read_text()
system = memory.split('static let extractionSystemPrompt = """\n')[1].split('\n"""')[0]
schema = treasure.split('schemaJSONData: Data(#"""')[1].split('"""#.utf8')[0]
rule = dedent(treasure.split('var prompt: String {')[1].split('"""')[1]).rstrip()
assert rule.startswith('\n\n另加') and 'shareToken=' in rule
(here/'snapshot.json').write_text(json.dumps(dict(system=system, rule=rule[1:],schema=json.loads(schema)),
                                            ensure_ascii=False, indent=2)+'\n')
