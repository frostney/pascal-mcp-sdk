{ Standalone level-1 URI template validation and matching. }

program MCP.UriTemplate.Test;

{$I MCP.inc}

uses
  SysUtils,

  fpjson,
  MCP.JSONRPC,
  MCP.UriTemplate,
  TestingPascalLibrary;

type
  TTemplateSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestRepeatedNames;
    procedure TestNameLength;
    procedure TestFinalCapture;
    procedure TestMatcherSingleVar;
    procedure TestMatcherMultiVar;
    procedure TestMatcherRejectsSlash;
    procedure TestMatcherLiteralMismatch;
    procedure TestMatcherTrailingExcess;
    procedure TestMatcherFullFollowingLiteral;
    procedure TestMatcherBacktracks;
    procedure TestMatcherPathologicalNoMatch;
    procedure TestMatcherPreservesPercentEncoding;
  end;

procedure TTemplateSuite.TestRepeatedNames;
const
  TEMPLATE = 'repo://{project}/items/{project}';
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(MatchUriTemplate(TEMPLATE, 'repo://blue/items/blue', Vars))
    .ToBe(False);
  Expect<Boolean>(Vars = nil).ToBe(True);
  Expect<Boolean>(MatchUriTemplate(TEMPLATE, 'repo://blue/items/red', Vars))
    .ToBe(False);
  Expect<Boolean>(Vars = nil).ToBe(True);
  // Names are exact, including case and variables sharing a prefix.
  Expect<Boolean>(MatchUriTemplate('repo://{a}/{A}/{ab}',
    'repo://one/two/three', Vars)).ToBe(True);
  try
    Expect<string>(Vars.Get('a', '')).ToBe('one');
    Expect<string>(Vars.Get('A', '')).ToBe('two');
    Expect<string>(Vars.Get('ab', '')).ToBe('three');
  finally
    Vars.Free;
  end;
end;

procedure TTemplateSuite.TestNameLength;
var
  Prefix, Template: string;
  Vars: TJSONObject;
begin
  Prefix := StringOfChar('x', 255);
  Expect<Boolean>(MatchUriTemplate('repo://{' + Prefix + '}', 'repo://one',
    Vars)).ToBe(True);
  try
    Expect<string>(Vars.Names[0]).ToBe(Prefix);
  finally
    Vars.Free;
  end;
  // Names differing only after byte 255 must never alias.
  Template := 'repo://{' + Prefix + 'a}/{' + Prefix + 'b}';
  {$IF FPC_FULLVERSION < 30204}
  Expect<Boolean>(MatchUriTemplate(Template, 'repo://one/two', Vars)).ToBe(False);
  Expect<Boolean>(Vars = nil).ToBe(True);
  {$ELSE}
  Expect<Boolean>(MatchUriTemplate(Template, 'repo://one/two', Vars)).ToBe(True);
  try
    Expect<string>(Vars.Get(Prefix + 'a', '')).ToBe('one');
    Expect<string>(Vars.Get(Prefix + 'b', '')).ToBe('two');
  finally
    Vars.Free;
  end;
  {$ENDIF}
end;

procedure TTemplateSuite.TestFinalCapture;
const
  TEMPLATE = 'repo://{org}.git/{name}';
var
  Name: string;
  Vars: TJSONObject;
begin
  Name := StringOfChar('a', 2048) + '%2F' + #$C3#$A9 + #$F0#$9F#$98#$80;
  Expect<Boolean>(MatchUriTemplate(TEMPLATE, 'repo://a.git.git/' + Name,
    Vars)).ToBe(True);
  try
    Expect<string>(Vars.Get('org', '')).ToBe('a.git');
    Expect<string>(Vars.Get('name', '')).ToBe(Name);
  finally
    Vars.Free;
  end;
  Expect<Boolean>(MatchUriTemplate(TEMPLATE, 'repo://a.git/', Vars))
    .ToBe(False);
  Expect<Boolean>(Vars = nil).ToBe(True);
  Expect<Boolean>(MatchUriTemplate(TEMPLATE, 'repo://a.git/a/b', Vars))
    .ToBe(False);
  Expect<Boolean>(Vars = nil).ToBe(True);
end;

procedure TTemplateSuite.TestMatcherSingleVar;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mem://shout/{text}', 'mem://shout/hello', Vars))
    .ToBe(True);
  Expect<string>(Vars.Get('text', '')).ToBe('hello');
  Vars.Free;
end;

procedure TTemplateSuite.TestMatcherMultiVar;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mem://pair/{a}/{b}', 'mem://pair/x/y', Vars))
    .ToBe(True);
  Expect<string>(Vars.Get('a', '')).ToBe('x');
  Expect<string>(Vars.Get('b', '')).ToBe('y');
  Vars.Free;
end;

procedure TTemplateSuite.TestMatcherRejectsSlash;
var
  Vars: TJSONObject;
begin
  // {text} must not swallow a path separator.
  Expect<Boolean>(
    MatchUriTemplate('mem://shout/{text}', 'mem://shout/a/b', Vars))
    .ToBe(False);
end;

procedure TTemplateSuite.TestMatcherLiteralMismatch;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mem://shout/{text}', 'mem://whisper/hello', Vars))
    .ToBe(False);
end;

procedure TTemplateSuite.TestMatcherTrailingExcess;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mem://pair/{a}/x', 'mem://pair/v/xy', Vars))
    .ToBe(False);
end;

procedure TTemplateSuite.TestMatcherFullFollowingLiteral;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mcp://example/{name}.json',
      'mcp://example/a.b.json', Vars)).ToBe(True);
  Expect<string>(Vars.Get('name', '')).ToBe('a.b');
  Vars.Free;
end;

procedure TTemplateSuite.TestMatcherBacktracks;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mcp://example/{name}.meta.json',
      'mcp://example/a.meta.meta.json', Vars)).ToBe(True);
  Expect<string>(Vars.Get('name', '')).ToBe('a.meta');
  Vars.Free;
end;

procedure TTemplateSuite.TestMatcherPathologicalNoMatch;
var
  StartedAt: QWord;
  Vars: TJSONObject;
begin
  StartedAt := GetTickCount64;
  Expect<Boolean>(MatchUriTemplate('{a}x{b}x{c}x{d}x{e}x{f}xZ',
    StringOfChar('x', 4096), Vars)).ToBe(False);
  Expect<Boolean>(GetTickCount64 - StartedAt < 2000).ToBe(True);
end;

procedure TTemplateSuite.TestMatcherPreservesPercentEncoding;
var
  Vars: TJSONObject;
begin
  Expect<Boolean>(
    MatchUriTemplate('mcp://example/{name}',
      'mcp://example/hello%20world', Vars)).ToBe(True);
  Expect<string>(Vars.Get('name', '')).ToBe('hello%20world');
  Vars.Free;
end;

procedure TTemplateSuite.SetupTests;
begin
  Test('names are unique and case sensitive', TestRepeatedNames);
  Test('capture names fit the compiler object keys', TestNameLength);
  Test('matcher: final capture after a repeated delimiter', TestFinalCapture);
  Test('matcher: single variable', TestMatcherSingleVar);
  Test('matcher: multiple variables', TestMatcherMultiVar);
  Test('matcher: variables never cross /', TestMatcherRejectsSlash);
  Test('matcher: literal mismatch fails', TestMatcherLiteralMismatch);
  Test('matcher: trailing excess fails', TestMatcherTrailingExcess);
  Test('matcher: complete following literal delimits variable',
    TestMatcherFullFollowingLiteral);
  Test('matcher: backtracks to a later following literal',
    TestMatcherBacktracks);
  Test('matcher: bounds pathological backtracking',
    TestMatcherPathologicalNoMatch);
  Test('matcher: percent encoding remains encoded',
    TestMatcherPreservesPercentEncoding);
end;

begin
  TestRunnerProgram.AddSuite(TTemplateSuite.Create('URI templates'));
  TestRunnerProgram.Run;
end.
