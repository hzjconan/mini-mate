"""Optional repository check. Compile the two Swift builders, compare to the frozen M1 input."""
import json
from pathlib import Path
import subprocess
import tempfile

HERE=Path(__file__).resolve().parent
SOURCES=HERE.parents[1]/'Packages/MiniMateKit/Sources'


def section(path,start,end):
    source=(SOURCES/path).read_text()
    return source[source.index(start):source.index(end,source.index(start))]


def verify():
    memory=section('MMMemory/MemoryMaintenance.swift',
                   '    nonisolated package static let extractionSystemPrompt',
                   '    private static func normalizedFactKey')
    schema=section('MMConversation/Text/BailianTextLLMProvider.swift',
                   '    public static func memoryExtractionResponseFormat',
                   '    public static func responseFormat(from')
    source="""import Foundation
struct RecordedTurn {var userText:String; var assistantText:String; var userEmotion:String?}
struct MemoryFactSnapshot {let id:UUID; let key:String; let content:String; var isObsolete=false}
enum Probe {
"""+memory.replace('nonisolated package ','').replace('package static','static')+schema+"""
}
let cases = try JSONSerialization.jsonObject(with:FileHandle.standardInput.readDataToEndOfFile()) as! [[String:Any]]
var users=[String]()
for c in cases {
    let turns=(c["turns"] as! [[String]]).map{RecordedTurn(userText:$0[0],assistantText:$0[1],userEmotion:nil)}
    let facts=(c["known"] as! [[String]]).map{MemoryFactSnapshot(id:UUID(),key:$0[0],content:$0[1])}
    precondition(facts.count <= 1)
    users.append(Probe.request(turns:turns,facts:facts,rolling:false).user)
}
let out:[String:Any]=["users":users,"system":Probe.extractionSystemPrompt,"format":Probe.memoryExtractionResponseFormat()]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:out))
"""
    with tempfile.TemporaryDirectory() as tmp:
        script=Path(tmp)/'check.swift'
        script.write_text(source)
        binary=Path(tmp)/'check'
        subprocess.run(['swiftc','-module-cache-path',str(Path(tmp)/'cache'),str(script),'-o',str(binary)],check=True)
        value=subprocess.check_output([str(binary)],input=(HERE/'merged/cases.json').read_bytes())
    if json.loads(value)!=json.loads((HERE/'merged/snapshot.json').read_text()):
        raise ValueError('Current Swift requests differ from M1 snapshot')


if __name__=='__main__':
    verify()
    print('M1 snapshot matches Swift builders')
