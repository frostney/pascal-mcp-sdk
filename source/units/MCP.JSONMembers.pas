unit MCP.JSONMembers;

// Exact key lookup shared by forms, capabilities and standalone schemas.
// No JSON-RPC initialization here. A schema-only host keeps its locale.

{$I MCP.inc}

interface

uses
  fpjson;

// The exact member's index in a borrowed object, or -1. A present
// key still counts when its value is nil (a JSON null on the wire).
function MCPMemberIndex(AObject: TJSONObject; const AName: string): Integer;

implementation

function MCPMemberIndex(AObject: TJSONObject; const AName: string): Integer;
begin
  Result := AObject.IndexOfName(AName);
  // IndexOfName can miss a nil value or match a shorter key.
  // Compare the complete stored name before trusting the index.
  if (Result >= 0) and (AObject.Names[Result] = AName) then
    Exit;
  for Result := 0 to AObject.Count - 1 do
    if AObject.Names[Result] = AName then
      Exit;
  Result := -1;
end;

end.
