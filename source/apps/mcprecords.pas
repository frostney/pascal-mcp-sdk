program mcprecords;

// Search a small catalog with an optional, strict filter. Each hit is
// a typed record in the result array. Requires FPC 3.3.1 with field RTTI.
{$I MCP.inc}

uses
  SysUtils,
  MCP.Protocol,
  MCP.RecordSchema,
  MCP.Server,
  MCP.Transport.Stdio;

type
  TScore = 0..100;
  TLimit = 1..200;
  TKind = (book, article);

  {$RTTI EXPLICIT FIELDS([vcPublic])}
  [MCPStrict]
  TFilter = record
  public
    [MCPDefault(0)]
    minScore: TScore;
    kind: TMCPOptional<TKind>;
  end;

  TSearchArgs = record
  public
    [MCPDescription('Words to find in the title')]
    query: string;
    [MCPDefault(20)]
    limit: TLimit;
    filter: TMCPOptional<TFilter>;
  end;

  THit = record
  public
    title: string;
    kind: TKind;
    score: TScore;
  end;

  TPage = record
  public
    items: array of THit;
    total: Integer;
  end;
  {$RTTI INHERIT}

const
  Catalog: array[0..2] of THit = (
    (title: 'Learning Pascal'; kind: book; score: 96),
    (title: 'Pascal records'; kind: article; score: 84),
    (title: 'Building a compiler'; kind: book; score: 71)
  );

function Matches(const AHit: THit; const AArgs: TSearchArgs): Boolean;
begin
  Result := (AArgs.query = '') or
    (Pos(LowerCase(AArgs.query), LowerCase(AHit.title)) > 0);
  if Result and AArgs.filter.HasValue then
    with AArgs.filter.Value do
      Result := (AHit.score >= minScore) and
        (not kind.HasValue or (AHit.kind = kind.Value));
end;

function Search(const AArgs: TSearchArgs): TPage;
var
  Hit: THit;
  Count: Integer;
begin
  Result := Default(TPage);
  for Hit in Catalog do
    if Matches(Hit, AArgs) then
    begin
      Inc(Result.total);
      Count := Length(Result.items);
      if Count < AArgs.limit then
      begin
        SetLength(Result.items, Count + 1);
        Result.items[Count] := Hit;
      end;
    end;
end;

function Summarize(const AArgs: TSearchArgs; const APage: TPage;
  const ACtx: TMCPRequestContext): string;
begin
  Result := Format('Showing %d of %d for "%s"', [Length(APage.items),
    APage.total, AArgs.query]);
end;

var
  Server: TMCPServer;
  Tools: TMCPTools;
begin
  Server := TMCPServer.Create('catalog', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.Register<TSearchArgs, TPage>('rich_search',
      'Search the catalog', Search, Summarize).ReadOnlyHint;
    RunMCPStdioServer(Server);
  finally
    Server.Free;
  end;
end.
