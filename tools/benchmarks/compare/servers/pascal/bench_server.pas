program bench_server;

// SDK benchmark server. Verify source/units against the release tag.
// Supports --mode greet|full, --transport stdio|http, --port <port>,
// and --fixtures <dir>.

{$I MCP.inc}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes,
  Math,
  StrUtils,
  SyncObjs,
  SysUtils,

  fpjson,
  jsonparser,

  MCP.Content,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server,
  MCP.Transport.HTTP,
  MCP.Transport.Stdio;

const
  // Synthetic recording format
  SidecarExtension = '.video.jsonl';
  SidecarFormatName = 'video-events';
  SidecarFormatVersion = 1;
  DefaultSidecarSampleHz = 30.0;
  InterpolatedGapSamples = 15;
  MinInterpolatedGapSeconds = 0.5;
  MaxInterpolatedGapSeconds = 2.0;
  MinBelievableSampleHz = 0.01;
  MaxSidecarLineDepth = 64;
  MaxSidecarLineBytes = 1024 * 1024;
  RenderedFileSuffix = '-rendered';

  ClipInfoOutputSchema =
    '{"type":"object","properties":{"path":{"type":"string"},' +
    '"bytes":{"type":"integer"},"sidecar_path":{"type":"string"},' +
    '"has_sidecar":{"type":"boolean"},"raw":{"type":"boolean"},' +
    '"fully_renderable":{"type":"boolean"},' +
    '"can_draw_cursor":{"type":"boolean"},' +
    '"can_zoom_on_click":{"type":"boolean"},' +
    '"cursor_already_baked":{"type":"boolean"},' +
    '"cursor_render":{"type":"string"},"target":{"type":"string"},' +
    '"baked_zoom_on_click":{"type":"boolean"},' +
    '"baked_follow_mouse":{"type":"boolean"},' +
    '"baked_window_follow":{"type":"boolean"},' +
    '"width":{"type":"integer"},"height":{"type":"integer"},' +
    '"scale":{"type":"integer"},"fps":{"type":"integer"},' +
    '"audio":{"type":"string"},' +
    '"duration_seconds":{"type":"number"},"frames":{"type":"integer"},' +
    '"pointer_samples":{"type":"integer"},"clicks":{"type":"integer"},' +
    '"usable_clicks":{"type":"integer"},' +
    '"sample_hz":{"type":"number"},' +
    '"max_sample_gap_seconds":{"type":"number"},' +
    '"interpolation_limit_seconds":{"type":"number"},' +
    '"finished":{"type":"boolean"},"reason":{"type":"string"},' +
    '"cursor_reason":{"type":"string"},"zoom_reason":{"type":"string"},' +
    '"sidecar_error":{"type":"string"},' +
    '"sidecar_skipped_lines":{"type":"integer"},' +
    '"render_output_path":{"type":"string"}},' +
    '"required":["path","bytes","sidecar_path","has_sidecar","raw",' +
    '"fully_renderable","can_draw_cursor","can_zoom_on_click",' +
    '"cursor_already_baked","render_output_path"]}';

  // Simulated display
  SnapshotNativeW = 3600;
  SnapshotNativeH = 2338;

type
  TLimit = 1..200;

  TSearchArgs = class(TMCPArgs)
  private
    FQuery: string;
    FLimit: TLimit;
  published
    property query: string read FQuery write FQuery;
    property limit: TLimit read FLimit write FLimit default 20;
  end;

  TCatalogItem = record
    Id: Integer;
    Title: string;
    LowerTitle: string;
  end;

  TSidecarSample = record
    Time: Double;
    X, Y: Double;
    SourceX, SourceY, SourceW, SourceH: Double;
  end;

  TSidecarButton = record
    Time: Double;
    X, Y: Double;
    Button: Integer;
    Down: Boolean;
  end;

  TSidecarHeader = record
    Version: Integer;
    TargetKind: string; // 'display' | 'window'
    PixelWidth, PixelHeight: Integer;
    Scale, Fps: Integer;
    SampleHz: Double;
    BaseX, BaseY, BaseWidth, BaseHeight: Double;
    MenuBarInset: Double;
    CursorRender: string; // 'smooth' | 'none' | 'system' | 'baked'
    BakedZoomOnClick: Boolean;
    BakedFollowMouse: Boolean;
    BakedWindowFollow: Boolean;
    AudioMode: string;
  end;

  TParsedSidecar = record
    Valid: Boolean;
    LoadError: string;
    Header: TSidecarHeader;
    HasHeader: Boolean;
    HasAnchor: Boolean;
    AnchorHost: Double;
    Samples: array of TSidecarSample;
    SampleCount: Integer;
    Buttons: array of TSidecarButton;
    ButtonCount: Integer;
    HasTrailer: Boolean;
    TrailerFrames: Int64;
    TrailerDuration: Double;
    SkippedLines: Integer;
  end;

  TVideoFixture = record
    Name: string;
    MoviePath: string;
    SidecarPath: string;
    MovieBytes: Int64;
    HasSidecarFile: Boolean;
    SidecarText: string;
    PrecomputedSummary: string;
    PrecomputedObj: TJSONObject;
  end;

  TSnapshotTrace = record
    TraceId: string;
    LastImageW: Integer;
    LastImageH: Integer;
    LastImageDisplay: string;
    ShotFormat: string;
    ShotMaxW: Integer;
    ShotMaxH: Integer;
  end;

var
  GInvariant: TFormatSettings;
  GFixturesDir: string = '';
  GCatalog: array of TCatalogItem;
  GVideoFixtures: array of TVideoFixture;
  GPngSmall: TBytes;
  GPngMedium: TBytes;
  GPngLarge: TBytes;
  GTraceLock: TCriticalSection;
  GTraces: array of TSnapshotTrace;

function InitInvariantFormat: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := ',';
end;

function ReadAllBytes(const APath: string): TBytes;
var
  FS: TFileStream;
  Len: Int64;
begin
  Result := nil;
  FS := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    Len := FS.Size;
    SetLength(Result, Len);
    if Len > 0 then
      FS.ReadBuffer(Result[0], Len);
  finally
    FS.Free;
  end;
end;

function ReadAllText(const APath: string): string;
var
  B: TBytes;
begin
  B := ReadAllBytes(APath);
  if Length(B) = 0 then
    Exit('');
  SetLength(Result, Length(B));
  Move(B[0], Result[1], Length(B));
end;

function FileSizeOfPath(const APath: string): Int64;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    Result := FS.Size;
  finally
    FS.Free;
  end;
end;

// Workload 1: greet

function GreetHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  // SDK SubsetValidate already enforced required string "name".
  Result := MCPTextResult('Hello, ' + AArguments.Get('name', '') + '!');
end;

// Workload 2: typed search

function SearchHandler(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  SArgs: TSearchArgs;
  Needle: string;
  I, Total, Emitted: Integer;
  Items: TJSONArray;
  ItemObj, Payload: TJSONObject;
begin
  SArgs := TSearchArgs(AArgs);
  Needle := LowerCase(SArgs.query);
  Items := TJSONArray.Create;
  Total := 0;
  Emitted := 0;
  for I := 0 to High(GCatalog) do
  begin
    if (Needle = '') or (Pos(Needle, GCatalog[I].LowerTitle) > 0) then
    begin
      Inc(Total);
      if Emitted < SArgs.limit then
      begin
        ItemObj := TJSONObject.Create;
        ItemObj.Add('title', GCatalog[I].Title);
        Items.Add(ItemObj);
        Inc(Emitted);
      end;
    end;
  end;
  Payload := TJSONObject.Create;
  Payload.Add('items', Items);
  Payload.Add('total', Total);
  Result := MCPStructuredResult(Payload.AsJSON, Payload);
end;

// Workload 3: Video clip_info

function SidecarPathFor(const AMoviePath: string): string;
begin
  if AMoviePath = '' then
    Exit('');
  Result := ChangeFileExt(AMoviePath, SidecarExtension);
end;

function DefaultMcpRenderPath(const AInputPath: string): string;
var
  Stem, Ext: string;
begin
  if AInputPath = '' then
    Exit('');
  Ext := ExtractFileExt(AInputPath);
  Stem := ChangeFileExt(AInputPath, '');
  if EndsText('-raw', Stem) then
    Exit(Copy(Stem, 1, Length(Stem) - 4) + Ext);
  Result := Stem + RenderedFileSuffix + Ext;
end;

function SidecarLineWithinLimits(const ALine: string): Boolean;
var
  I, Depth: Integer;
  InStr, Esc: Boolean;
begin
  if Length(ALine) > MaxSidecarLineBytes then
    Exit(False);
  Depth := 0;
  InStr := False;
  Esc := False;
  for I := 1 to Length(ALine) do
  begin
    if InStr then
    begin
      if Esc then
        Esc := False
      else if ALine[I] = '\' then
        Esc := True
      else if ALine[I] = '"' then
        InStr := False;
    end
    else
    begin
      case ALine[I] of
        '"': InStr := True;
        '{', '[':
          begin
            Inc(Depth);
            if Depth > MaxSidecarLineDepth then
              Exit(False);
          end;
        '}', ']':
          if Depth > 0 then
            Dec(Depth);
      end;
    end;
  end;
  Result := True;
end;

function IsFiniteDouble(V: Double): Boolean;
begin
  Result := (not IsNan(V)) and (not IsInfinite(V));
end;

function ParseSidecarText(const AText: string): TParsedSidecar;
var
  PosIdx, Len, LineStart, LineEnd: Integer;
  Line, Kind, FmtName: string;
  Data: TJSONData;
  Obj: TJSONObject;
  Sample: TSidecarSample;
  Btn: TSidecarButton;
  CarryX, CarryY, CarryW, CarryH: Double;
  HasCarry: Boolean;
  TooNew, ForeignFmt: Boolean;
  ForeignFmtName: string;
  Cap: Integer;
  SavedMask: TFPUExceptionMask;
begin
  Result := Default(TParsedSidecar);
  Result.Header.Version := SidecarFormatVersion;
  Result.Header.SampleHz := DefaultSidecarSampleHz;
  Result.Header.TargetKind := 'display';
  Result.Header.CursorRender := 'none';
  Result.Header.AudioMode := 'none';
  HasCarry := False;
  CarryX := 0; CarryY := 0; CarryW := 0; CarryH := 0;
  TooNew := False;
  ForeignFmt := False;
  ForeignFmtName := '';

  Len := Length(AText);
  PosIdx := 1;
  while PosIdx <= Len do
  begin
    LineStart := PosIdx;
    while (PosIdx <= Len) and (AText[PosIdx] <> #10) do
      Inc(PosIdx);
    LineEnd := PosIdx - 1;
    if (LineEnd >= LineStart) and (AText[LineEnd] = #13) then
      Dec(LineEnd);
    Inc(PosIdx); // skip LF

    Line := Trim(Copy(AText, LineStart, LineEnd - LineStart + 1));
    if Line = '' then
      Continue;
    if not SidecarLineWithinLimits(Line) then
    begin
      Inc(Result.SkippedLines);
      Continue;
    end;

    Data := nil;
    SavedMask := GetExceptionMask;
    SetExceptionMask(SavedMask + [exOverflow]);
    try
      try
        Data := GetJSON(Line);
        if (Data = nil) or not (Data is TJSONObject) then
        begin
          Inc(Result.SkippedLines);
          Continue;
        end;
        Obj := TJSONObject(Data);
        Kind := Obj.Get('k', '');
        if Kind = 'header' then
        begin
          FmtName := Obj.Get('format', '');
          if FmtName <> SidecarFormatName then
          begin
            ForeignFmt := True;
            ForeignFmtName := FmtName;
            Break;
          end;
          Result.Header.Version := Obj.Get('version', 1);
          if Result.Header.Version > SidecarFormatVersion then
          begin
            TooNew := True;
            Break;
          end;
          Result.Header.TargetKind := Obj.Get('target', 'display');
          Result.Header.PixelWidth := Obj.Get('pixelWidth', 0);
          Result.Header.PixelHeight := Obj.Get('pixelHeight', 0);
          Result.Header.Scale := Obj.Get('scale', 1);
          Result.Header.Fps := Obj.Get('fps', 30);
          Result.Header.SampleHz := Obj.Get('sampleHz', TJSONFloat(DefaultSidecarSampleHz));
          Result.Header.BaseX := Obj.Get('baseX', TJSONFloat(0));
          Result.Header.BaseY := Obj.Get('baseY', TJSONFloat(0));
          Result.Header.BaseWidth := Obj.Get('baseWidth', TJSONFloat(0));
          Result.Header.BaseHeight := Obj.Get('baseHeight', TJSONFloat(0));
          Result.Header.MenuBarInset := Obj.Get('menuBarInset', TJSONFloat(0));
          Result.Header.CursorRender := Obj.Get('cursor', 'none');
          Result.Header.BakedZoomOnClick := Obj.Get('bakedZoomOnClick', False);
          Result.Header.BakedFollowMouse := Obj.Get('bakedFollowMouse', False);
          Result.Header.BakedWindowFollow := Obj.Get('bakedWindowFollow', False);
          Result.Header.AudioMode := Obj.Get('audio', 'none');
          Result.HasHeader := True;
        end
        else if Kind = 'anchor' then
        begin
          Result.AnchorHost := Obj.Get('host', TJSONFloat(0));
          if not IsFiniteDouble(Result.AnchorHost) then
            Inc(Result.SkippedLines)
          else
            Result.HasAnchor := True;
        end
        else if Kind = 'cursor' then
        begin
          if not HasCarry then
          begin
            CarryX := Result.Header.BaseX;
            CarryY := Result.Header.BaseY;
            CarryW := Result.Header.BaseWidth;
            CarryH := Result.Header.BaseHeight;
            HasCarry := True;
          end;
          Sample.Time := Obj.Get('t', TJSONFloat(0));
          Sample.X := Obj.Get('x', TJSONFloat(0));
          Sample.Y := Obj.Get('y', TJSONFloat(0));
          Sample.SourceX := Obj.Get('sx', TJSONFloat(CarryX));
          Sample.SourceY := Obj.Get('sy', TJSONFloat(CarryY));
          Sample.SourceW := Obj.Get('sw', TJSONFloat(CarryW));
          Sample.SourceH := Obj.Get('sh', TJSONFloat(CarryH));
          if not (IsFiniteDouble(Sample.Time) and IsFiniteDouble(Sample.X) and
                  IsFiniteDouble(Sample.Y) and IsFiniteDouble(Sample.SourceX) and
                  IsFiniteDouble(Sample.SourceY) and IsFiniteDouble(Sample.SourceW) and
                  IsFiniteDouble(Sample.SourceH)) then
          begin
            Inc(Result.SkippedLines);
            Continue;
          end;
          CarryX := Sample.SourceX;
          CarryY := Sample.SourceY;
          CarryW := Sample.SourceW;
          CarryH := Sample.SourceH;
          if (Result.SampleCount > 0) and
             (Sample.Time <= Result.Samples[Result.SampleCount - 1].Time) then
          begin
            Inc(Result.SkippedLines);
            Continue;
          end;
          if Result.SampleCount >= Length(Result.Samples) then
          begin
            Cap := Length(Result.Samples) * 2;
            if Cap < 64 then Cap := 64;
            SetLength(Result.Samples, Cap);
          end;
          Result.Samples[Result.SampleCount] := Sample;
          Inc(Result.SampleCount);
        end
        else if Kind = 'button' then
        begin
          Btn.Time := Obj.Get('t', TJSONFloat(0));
          Btn.X := Obj.Get('x', TJSONFloat(0));
          Btn.Y := Obj.Get('y', TJSONFloat(0));
          Btn.Button := Obj.Get('n', 0);
          Btn.Down := Obj.Get('d', False);
          if not (IsFiniteDouble(Btn.Time) and IsFiniteDouble(Btn.X) and IsFiniteDouble(Btn.Y)) then
          begin
            Inc(Result.SkippedLines);
            Continue;
          end;
          if Result.ButtonCount >= Length(Result.Buttons) then
          begin
            Cap := Length(Result.Buttons) * 2;
            if Cap < 16 then Cap := 16;
            SetLength(Result.Buttons, Cap);
          end;
          Result.Buttons[Result.ButtonCount] := Btn;
          Inc(Result.ButtonCount);
        end
        else if Kind = 'trailer' then
        begin
          Result.TrailerFrames := Obj.Get('frames', Int64(0));
          Result.TrailerDuration := Obj.Get('duration', TJSONFloat(0));
          if not IsFiniteDouble(Result.TrailerDuration) then
            Inc(Result.SkippedLines)
          else
            Result.HasTrailer := True;
        end
        else
          Inc(Result.SkippedLines);
      except
        on Exception do
          Inc(Result.SkippedLines);
      end;
    finally
      Data.Free;
      ClearExceptions(False);
      SetExceptionMask(SavedMask);
    end;
  end;

  if ForeignFmt then
  begin
    Result.Valid := False;
    if ForeignFmtName = '' then
      Result.LoadError := 'Missing event format, expected "' + SidecarFormatName + '"'
    else
      Result.LoadError := Format('Invalid event format "%s", not "%s"', [ForeignFmtName, SidecarFormatName]);
    Exit;
  end;
  if TooNew then
  begin
    Result.Valid := False;
    Result.LoadError := Format('Event schema version %d differs from version %d', [Result.Header.Version, SidecarFormatVersion]);
    Exit;
  end;
  Result.Valid := True;
end;

function MaxInterpolatedGapOf(const ALog: TParsedSidecar): Double;
begin
  Result := MinInterpolatedGapSeconds;
  if ALog.Header.SampleHz >= MinBelievableSampleHz then
    Result := Max(Result, InterpolatedGapSamples / ALog.Header.SampleHz);
  Result := Min(MaxInterpolatedGapSeconds, Result);
end;

function LargestSampleGapOf(const ALog: TParsedSidecar): Double;
var
  I: Integer;
  Gap: Double;
begin
  Result := 0.0;
  if ALog.SampleCount < 2 then
    Exit;
  for I := 1 to ALog.SampleCount - 1 do
  begin
    Gap := ALog.Samples[I].Time - ALog.Samples[I - 1].Time;
    if Gap > Result then
      Result := Gap;
  end;
end;

function FramingRectAtOf(const ALog: TParsedSidecar; AMovieSec: Double;
  out AStale: Boolean; out FX, FY, FW, FH: Double): Boolean;
var
  Target, LastT, GapLimit: Double;
  Lo, Hi, Mid: Integer;
begin
  FX := ALog.Header.BaseX;
  FY := ALog.Header.BaseY;
  FW := ALog.Header.BaseWidth;
  FH := ALog.Header.BaseHeight;
  AStale := False;
  Result := True;
  if (not ALog.HasAnchor) or (ALog.SampleCount = 0) then
    Exit;
  Target := ALog.AnchorHost + AMovieSec;
  LastT := ALog.Samples[ALog.SampleCount - 1].Time;
  GapLimit := MaxInterpolatedGapOf(ALog);
  if Target > LastT + GapLimit then
  begin
    AStale := True;
    Exit;
  end;
  if Target <= ALog.Samples[0].Time then
  begin
    FX := ALog.Samples[0].SourceX;
    FY := ALog.Samples[0].SourceY;
    FW := ALog.Samples[0].SourceW;
    FH := ALog.Samples[0].SourceH;
    Exit;
  end;
  if Target >= LastT then
  begin
    FX := ALog.Samples[ALog.SampleCount - 1].SourceX;
    FY := ALog.Samples[ALog.SampleCount - 1].SourceY;
    FW := ALog.Samples[ALog.SampleCount - 1].SourceW;
    FH := ALog.Samples[ALog.SampleCount - 1].SourceH;
    Exit;
  end;
  Lo := 0;
  Hi := ALog.SampleCount - 1;
  while Hi - Lo > 1 do
  begin
    Mid := (Lo + Hi) div 2;
    if ALog.Samples[Mid].Time <= Target then
      Lo := Mid
    else
      Hi := Mid;
  end;
  FX := ALog.Samples[Lo].SourceX;
  FY := ALog.Samples[Lo].SourceY;
  FW := ALog.Samples[Lo].SourceW;
  FH := ALog.Samples[Lo].SourceH;
end;

function UsableClicksCountOf(const ALog: TParsedSidecar): Integer;
var
  I: Integer;
  Ev: TSidecarButton;
  Sec, FX, FY, FW, FH: Double;
  Stale: Boolean;
begin
  Result := 0;
  if (not ALog.HasAnchor) or (ALog.Header.TargetKind = 'window') or
     (ALog.Header.BaseWidth <= 0) or (ALog.Header.BaseHeight <= 0) then
    Exit;
  for I := 0 to ALog.ButtonCount - 1 do
  begin
    Ev := ALog.Buttons[I];
    if (not Ev.Down) or (Ev.Button <> 0) then
      Continue;
    if Ev.Y < ALog.Header.MenuBarInset then
      Continue;
    Sec := Ev.Time - ALog.AnchorHost;
    FramingRectAtOf(ALog, Sec, Stale, FX, FY, FW, FH);
    if Stale or (FW <= 0) or (FH <= 0) then
    begin
      FX := ALog.Header.BaseX;
      FY := ALog.Header.BaseY;
      FW := ALog.Header.BaseWidth;
      FH := ALog.Header.BaseHeight;
    end;
    if (Ev.X >= FX) and (Ev.X <= FX + FW) and (Ev.Y >= FY) and (Ev.Y <= FY + FH) then
      Inc(Result);
  end;
end;

function IsRawTakeOf(const AH: TSidecarHeader): Boolean;
begin
  Result := ((AH.CursorRender = 'none') or (AH.CursorRender = 'smooth')) and
            (not AH.BakedZoomOnClick) and (not AH.BakedFollowMouse) and
            (not AH.BakedWindowFollow);
end;

procedure BuildClipInfoResult(const AMoviePath, ASidecarPath: string;
  AMovieBytes: Int64; AHasLog: Boolean; const ALog: TParsedSidecar;
  const ALoadError: string; out ASummary: string; out AObj: TJSONObject);
var
  CursorAlreadyBaked, Mappable, CanDrawCursor, CanZoomOnClick, FullyRenderable: Boolean;
  Reason, CursorReason, ZoomReason, Effects: string;
  Gap, Limit: Double;
  UsableClicks: Integer;
begin
  CursorAlreadyBaked := False;
  CanDrawCursor := False;
  CanZoomOnClick := False;
  FullyRenderable := False;
  Reason := '';
  CursorReason := '';
  ZoomReason := '';

  if not AHasLog then
    Reason := 'Recording has no event file'
  else
  begin
    CursorAlreadyBaked := (ALog.Header.CursorRender = 'system') or (ALog.Header.CursorRender = 'baked');
    Mappable := (ALog.Header.TargetKind <> 'window') and ALog.HasAnchor and
                (ALog.SampleCount > 0) and (ALog.Header.BaseWidth > 0) and
                (ALog.Header.BaseHeight > 0);
    if not Mappable then
    begin
      if ALog.Header.TargetKind = 'window' then
        Reason := 'Window coordinates unavailable'
      else if not ALog.HasAnchor then
        Reason := 'Missing time anchor'
      else if ALog.SampleCount = 0 then
        Reason := 'No pointer samples'
      else
        Reason := 'No display rectangle';
    end
    else
    begin
      CanDrawCursor := not CursorAlreadyBaked;
      FullyRenderable := IsRawTakeOf(ALog.Header);
      CanZoomOnClick := (ALog.ButtonCount > 0) and (not ALog.Header.BakedZoomOnClick);
      if not CanDrawCursor then
        CursorReason := 'Cursor embedded in video';
      if ALog.Header.BakedZoomOnClick then
        ZoomReason := 'Click zoom already applied'
      else if ALog.ButtonCount = 0 then
        ZoomReason := 'No clicks recorded';

      if CursorReason <> '' then
        Reason := CursorReason
      else if ALog.Header.BakedZoomOnClick then
        Reason := ZoomReason
      else if not FullyRenderable then
        Reason := 'Fixed framing'
      else
        Reason := ZoomReason;
    end;
  end;

  AObj := TJSONObject.Create;
  AObj.Add('path', AMoviePath);
  AObj.Add('bytes', AMovieBytes);
  AObj.Add('sidecar_path', ASidecarPath);
  AObj.Add('has_sidecar', AHasLog);
  AObj.Add('raw', AHasLog and IsRawTakeOf(ALog.Header));
  AObj.Add('fully_renderable', FullyRenderable);
  AObj.Add('can_draw_cursor', CanDrawCursor);
  AObj.Add('can_zoom_on_click', CanZoomOnClick);
  AObj.Add('cursor_already_baked', CursorAlreadyBaked);
  AObj.Add('render_output_path', DefaultMcpRenderPath(AMoviePath));
  if Reason <> '' then
    AObj.Add('reason', Reason);
  if CursorReason <> '' then
    AObj.Add('cursor_reason', CursorReason);
  if ZoomReason <> '' then
    AObj.Add('zoom_reason', ZoomReason);
  if (not AHasLog) and (ALoadError <> '') then
    AObj.Add('sidecar_error', ALoadError);

  if not AHasLog then
  begin
    ASummary := AMoviePath + ': Event file unavailable';
    if ALoadError <> '' then
      ASummary := ASummary + ' (' + ALoadError + ')';
    Exit;
  end;

  UsableClicks := UsableClicksCountOf(ALog);
  Gap := LargestSampleGapOf(ALog);
  Limit := MaxInterpolatedGapOf(ALog);

  AObj.Add('cursor_render', ALog.Header.CursorRender);
  AObj.Add('target', ALog.Header.TargetKind);
  AObj.Add('baked_zoom_on_click', ALog.Header.BakedZoomOnClick);
  AObj.Add('baked_follow_mouse', ALog.Header.BakedFollowMouse);
  AObj.Add('baked_window_follow', ALog.Header.BakedWindowFollow);
  AObj.Add('width', ALog.Header.PixelWidth);
  AObj.Add('height', ALog.Header.PixelHeight);
  AObj.Add('scale', ALog.Header.Scale);
  AObj.Add('fps', ALog.Header.Fps);
  AObj.Add('audio', ALog.Header.AudioMode);
  AObj.Add('sample_hz', ALog.Header.SampleHz);
  AObj.Add('pointer_samples', Int64(ALog.SampleCount));
  AObj.Add('clicks', ALog.ButtonCount);
  AObj.Add('usable_clicks', UsableClicks);
  AObj.Add('max_sample_gap_seconds', Gap);
  AObj.Add('interpolation_limit_seconds', Limit);
  AObj.Add('finished', ALog.HasTrailer);
  AObj.Add('sidecar_skipped_lines', ALog.SkippedLines);
  if ALog.HasTrailer then
  begin
    AObj.Add('duration_seconds', ALog.TrailerDuration);
    AObj.Add('frames', ALog.TrailerFrames);
  end;

  Effects := '';
  if CanDrawCursor then
    Effects := 'cursor';
  if CanZoomOnClick then
    if Effects = '' then
      Effects := 'zoom'
    else
      Effects := Effects + ' and zoom';
  if Effects = '' then
    Effects := 'nothing'
  else
    Effects := Effects + ' available for replay';
  ASummary := Format('%s: %dx%d, %d pointer samples, %d clicks, cursor %s in this video. %s',
    [AMoviePath, ALog.Header.PixelWidth, ALog.Header.PixelHeight,
     ALog.SampleCount, ALog.ButtonCount, ALog.Header.CursorRender, Effects]);
  if Reason <> '' then
    ASummary := ASummary + ' (' + Reason + ')';
  if CanDrawCursor and (Gap > Limit) then
    ASummary := ASummary + Format('. Sample gap %.1fs exceeds %.1fs',
      [Gap, Limit], GInvariant);
  if ALog.SkippedLines = 1 then
    ASummary := ASummary + '. 1 invalid event line skipped'
  else if ALog.SkippedLines > 1 then
    ASummary := ASummary + Format('. %d invalid event lines skipped', [ALog.SkippedLines]);
end;

function FindVideoFixture(const APath: string): Integer;
var
  I: Integer;
  BaseName: string;
begin
  BaseName := ExtractFileName(APath);
  for I := 0 to High(GVideoFixtures) do
    if (GVideoFixtures[I].MoviePath = APath) or
       (ExtractFileName(GVideoFixtures[I].MoviePath) = BaseName) then
      Exit(I);
  Result := -1;
end;

function ClipInfoPreloadedHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Path, Summary, LoadErr: string;
  Idx: Integer;
  Parsed: TParsedSidecar;
  HasLog: Boolean;
  Obj: TJSONObject;
begin
  // SDK SubsetValidate already enforced required string "path".
  Path := AArguments.Get('path', '');
  if Path = '' then
    Exit(MCPErrorResult('"path" is required: the movie to describe'));
  Idx := FindVideoFixture(Path);
  if Idx < 0 then
    Exit(MCPErrorResult('no such file: ' + Path));

  Parsed := Default(TParsedSidecar);
  LoadErr := '';
  HasLog := False;
  if GVideoFixtures[Idx].HasSidecarFile then
  begin
    Parsed := ParseSidecarText(GVideoFixtures[Idx].SidecarText);
    HasLog := Parsed.Valid;
    LoadErr := Parsed.LoadError;
  end
  else
    LoadErr := 'no event sidecar at ' + GVideoFixtures[Idx].SidecarPath;

  BuildClipInfoResult(GVideoFixtures[Idx].MoviePath, GVideoFixtures[Idx].SidecarPath,
    GVideoFixtures[Idx].MovieBytes, HasLog, Parsed, LoadErr, Summary, Obj);
  Result := MCPStructuredResult(Summary, Obj);
end;

function ClipInfoPrecomputedHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Path: string;
  Idx: Integer;
  Obj: TJSONObject;
begin
  // SDK SubsetValidate already enforced required string "path".
  Path := AArguments.Get('path', '');
  if Path = '' then
    Exit(MCPErrorResult('"path" is required: the movie to describe'));
  Idx := FindVideoFixture(Path);
  if Idx < 0 then
    Exit(MCPErrorResult('no such file: ' + Path));
  // PrecomputedObj is immutable after LoadFixtures; Clone reads only immutable
  // members and returns a fresh owned TJSONObject for MCPStructuredResult.
  Obj := GVideoFixtures[Idx].PrecomputedObj.Clone as TJSONObject;
  Result := MCPStructuredResult(GVideoFixtures[Idx].PrecomputedSummary, Obj);
end;

function ClipInfoFsHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Path, SidecarPath, Summary, LoadErr, Text: string;
  MovieBytes: Int64;
  Idx: Integer;
  Parsed: TParsedSidecar;
  HasLog: Boolean;
  Obj: TJSONObject;
begin
  // SDK SubsetValidate already enforced required string "path".
  Path := AArguments.Get('path', '');
  if Path = '' then
    Exit(MCPErrorResult('"path" is required: the movie to describe'));
  Idx := FindVideoFixture(Path);
  if Idx < 0 then
    Exit(MCPErrorResult('no such file: ' + Path));
  Path := GVideoFixtures[Idx].MoviePath;
  if not FileExists(Path) then
    Exit(MCPErrorResult('no such file: ' + Path));
  MovieBytes := FileSizeOfPath(Path);
  SidecarPath := SidecarPathFor(Path);
  Parsed := Default(TParsedSidecar);
  LoadErr := '';
  HasLog := False;
  if FileExists(SidecarPath) then
  begin
    Text := ReadAllText(SidecarPath);
    Parsed := ParseSidecarText(Text);
    HasLog := Parsed.Valid;
    LoadErr := Parsed.LoadError;
  end
  else
    LoadErr := 'no event sidecar at ' + SidecarPath;

  BuildClipInfoResult(Path, SidecarPath, MovieBytes, HasLog, Parsed, LoadErr, Summary, Obj);
  Result := MCPStructuredResult(Summary, Obj);
end;

// Workload 4: Snapshot synthetic images

procedure FitDimensions(ASrcW, ASrcH, AMaxW, AMaxH: Integer;
  out AOutW, AOutH: Integer);
var
  Scale, ScaleH: Double;
begin
  AOutW := ASrcW;
  AOutH := ASrcH;
  if (ASrcW <= 0) or (ASrcH <= 0) then Exit;
  Scale := 1.0;
  if AMaxW > 0 then Scale := AMaxW / ASrcW;
  ScaleH := 1.0;
  if AMaxH > 0 then ScaleH := AMaxH / ASrcH;
  if ScaleH < Scale then Scale := ScaleH;
  if Scale >= 1.0 then Exit;
  AOutW := Round(ASrcW * Scale);
  if AOutW < 1 then AOutW := 1;
  AOutH := Round(ASrcH * Scale);
  if AOutH < 1 then AOutH := 1;
end;

function MapImageToNative(AImage, AImageSize, ANativeSize: Integer): Integer;
begin
  if (AImageSize <= 0) or (ANativeSize <= 0) then
    Exit(AImage);
  if AImage <= 0 then
    Exit(0);
  if AImage >= AImageSize then
    Exit(ANativeSize - 1);
  Result := (Int64(2) * AImage * ANativeSize + AImageSize) div (Int64(2) * AImageSize);
  if Result > ANativeSize - 1 then
    Result := ANativeSize - 1;
end;

function SelectPngForDimensions(AW, AH: Integer): TBytes;
begin
  if (AW = 1200) and (AH = 779) then
    Result := GPngSmall
  else if (AW = 2000) and (AH = 1299) then
    Result := GPngMedium
  else
    Result := GPngLarge;
end;

function FormatScreenshotNote(AW, AH: Integer; const AFormat: string): string;
begin
  Result := Format('screenshot %dx%d %s', [AW, AH, AFormat]);
  if (AW <> SnapshotNativeW) or (AH <> SnapshotNativeH) then
    Result := Result + Format(
      '. Source size %dx%d (factors %.4fx/%.4fy). Use the displayed image coordinates to select a point.',
      [SnapshotNativeW, SnapshotNativeH, SnapshotNativeW / AW, SnapshotNativeH / AH],
      GInvariant)
  else
    Result := Result + ' (native resolution with a one-to-one coordinate mapping)';
end;

function FindOrCreateTraceIndex(const ATraceId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GTraces) do
    if GTraces[I].TraceId = ATraceId then
      Exit(I);
  Result := Length(GTraces);
  SetLength(GTraces, Result + 1);
  GTraces[Result].TraceId := ATraceId;
  GTraces[Result].LastImageW := 0;
  GTraces[Result].LastImageH := 0;
  GTraces[Result].LastImageDisplay := '';
  GTraces[Result].ShotFormat := 'png';
  GTraces[Result].ShotMaxW := 0;
  GTraces[Result].ShotMaxH := 0;
end;

function ScreenshotHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Fmt, Disp, TraceId, Note: string;
  MaxW, MaxH, OutW, OutH, Idx: Integer;
  D: TJSONData;
  PngBytes: TBytes;
begin
  // SDK SubsetValidate already enforced types, enum, integer bounds (>= 1),
  // and seeded defaults ("png", "primary", "default").
  Fmt := AArguments.Get('format', 'png');
  Disp := AArguments.Get('display', 'primary');
  TraceId := AArguments.Get('trace_id', 'default');
  if TraceId = '' then
    TraceId := 'default';
  MaxW := 0;
  MaxH := 0;
  D := AArguments.Find('maxWidth');
  if D <> nil then
    MaxW := D.AsInteger;
  D := AArguments.Find('maxHeight');
  if D <> nil then
    MaxH := D.AsInteger;

  FitDimensions(SnapshotNativeW, SnapshotNativeH, MaxW, MaxH, OutW, OutH);

  GTraceLock.Acquire;
  try
    Idx := FindOrCreateTraceIndex(TraceId);
    GTraces[Idx].LastImageW := OutW;
    GTraces[Idx].LastImageH := OutH;
    if (Disp = '') or (Disp = 'primary') then
    begin
      GTraces[Idx].LastImageDisplay := '';
      GTraces[Idx].ShotFormat := Fmt;
      GTraces[Idx].ShotMaxW := MaxW;
      GTraces[Idx].ShotMaxH := MaxH;
    end
    else
      GTraces[Idx].LastImageDisplay := Disp;
  finally
    GTraceLock.Release;
  end;

  PngBytes := SelectPngForDimensions(OutW, OutH);
  Note := FormatScreenshotNote(OutW, OutH, Fmt);
  // MCPImageContent encodes PngBytes to base64 exactly once.
  Result := MCPContentResult([
    MCPImageContent(PngBytes, 'image/png'),
    MCPTextContent(Note)
  ]);
end;

function ClickHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Px, Py, Nx, Ny, LastW, LastH, ShotMaxW, ShotMaxH, OutW, OutH, Idx: Integer;
  Space, TraceId, Where, ActionNote, ShotFmt, ShotNote: string;
  ThenShot: Boolean;
  PngBytes: TBytes;
begin
  // SDK SubsetValidate already enforced required integer px/py, enums
  // (button, space), boolean then_screenshot, settle_ms (0..5000), trace_id,
  // and seeded defaults.
  Px := AArguments.Get('px', 0);
  Py := AArguments.Get('py', 0);
  Space := AArguments.Get('space', 'image');
  ThenShot := AArguments.Get('then_screenshot', True);
  TraceId := AArguments.Get('trace_id', 'default');
  if TraceId = '' then
    TraceId := 'default';

  GTraceLock.Acquire;
  try
    Idx := FindOrCreateTraceIndex(TraceId);
    LastW := GTraces[Idx].LastImageW;
    LastH := GTraces[Idx].LastImageH;
    ShotFmt := GTraces[Idx].ShotFormat;
    ShotMaxW := GTraces[Idx].ShotMaxW;
    ShotMaxH := GTraces[Idx].ShotMaxH;
    if (Space = 'image') and ((LastW <= 0) or (LastH <= 0)) then
    begin
      FitDimensions(SnapshotNativeW, SnapshotNativeH, ShotMaxW, ShotMaxH, LastW, LastH);
      GTraces[Idx].LastImageW := LastW;
      GTraces[Idx].LastImageH := LastH;
    end;
    FitDimensions(SnapshotNativeW, SnapshotNativeH, ShotMaxW, ShotMaxH, OutW, OutH);
    if ThenShot then
    begin
      GTraces[Idx].LastImageW := OutW;
      GTraces[Idx].LastImageH := OutH;
    end;
  finally
    GTraceLock.Release;
  end;

  Nx := Px;
  Ny := Py;
  if Space = 'image' then
  begin
    Nx := MapImageToNative(Px, LastW, SnapshotNativeW);
    Ny := MapImageToNative(Py, LastH, SnapshotNativeH);
  end;
  if (Nx = Px) and (Ny = Py) then
    Where := Format('(%d, %d)', [Nx, Ny])
  else
    Where := Format('image (%d, %d) -> native (%d, %d)', [Px, Py, Nx, Ny]);
  ActionNote := 'clicked at ' + Where;

  if not ThenShot then
    Exit(MCPTextResult(ActionNote));

  PngBytes := SelectPngForDimensions(OutW, OutH);
  ShotNote := FormatScreenshotNote(OutW, OutH, ShotFmt);
  Result := MCPContentResult([
    MCPTextContent(ActionNote),
    MCPImageContent(PngBytes, 'image/png'),
    MCPTextContent(ShotNote)
  ]);
end;

// Fixture Loading

procedure LoadFixtures(const ADir: string);
const
  VideoCases: array[0..6] of string = (
    'sparse', 'outside_frame', 'dense', 'missing_sidecar',
    'incomplete', 'fixed_cursor', 'no_clicks'
  );
var
  CatData: TJSONData;
  CatArr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
  BaseDir, MoviePath, SidecarPath, Summary, LoadErr: string;
  Parsed: TParsedSidecar;
  HasLog: Boolean;
  PreObj: TJSONObject;
begin
  BaseDir := ExpandFileName(ADir);

  // 1. Search catalog
  CatData := GetJSON(ReadAllText(IncludeTrailingPathDelimiter(BaseDir) + 'catalog.json'));
  try
    CatArr := CatData as TJSONArray;
    SetLength(GCatalog, CatArr.Count);
    for I := 0 to CatArr.Count - 1 do
    begin
      ItemObj := CatArr.Objects[I];
      GCatalog[I].Id := ItemObj.Get('id', 0);
      GCatalog[I].Title := ItemObj.Get('title', '');
      GCatalog[I].LowerTitle := LowerCase(GCatalog[I].Title);
    end;
  finally
    CatData.Free;
  end;

  // 2. Video fixtures (preloaded bytes + precomputed answers)
  SetLength(GVideoFixtures, Length(VideoCases));
  for I := 0 to High(VideoCases) do
  begin
    MoviePath := IncludeTrailingPathDelimiter(BaseDir) + 'video' + DirectorySeparator + VideoCases[I] + '.mp4';
    SidecarPath := SidecarPathFor(MoviePath);
    GVideoFixtures[I].Name := VideoCases[I];
    GVideoFixtures[I].MoviePath := MoviePath;
    GVideoFixtures[I].SidecarPath := SidecarPath;
    GVideoFixtures[I].MovieBytes := FileSizeOfPath(MoviePath);
    GVideoFixtures[I].HasSidecarFile := FileExists(SidecarPath);
    if GVideoFixtures[I].HasSidecarFile then
      GVideoFixtures[I].SidecarText := ReadAllText(SidecarPath)
    else
      GVideoFixtures[I].SidecarText := '';

    Parsed := Default(TParsedSidecar);
    LoadErr := '';
    HasLog := False;
    if GVideoFixtures[I].HasSidecarFile then
    begin
      Parsed := ParseSidecarText(GVideoFixtures[I].SidecarText);
      HasLog := Parsed.Valid;
      LoadErr := Parsed.LoadError;
    end
    else
      LoadErr := 'no event sidecar at ' + SidecarPath;

    BuildClipInfoResult(MoviePath, SidecarPath, GVideoFixtures[I].MovieBytes,
      HasLog, Parsed, LoadErr, Summary, PreObj);
    GVideoFixtures[I].PrecomputedSummary := Summary;
    GVideoFixtures[I].PrecomputedObj := PreObj;
  end;

  // 3. Snapshot PNGs (raw bytes, NOT pre-base64'd)
  GPngSmall := ReadAllBytes(IncludeTrailingPathDelimiter(BaseDir) + 'snapshot' + DirectorySeparator + 'snapshot_small_1200x779.png');
  GPngMedium := ReadAllBytes(IncludeTrailingPathDelimiter(BaseDir) + 'snapshot' + DirectorySeparator + 'snapshot_medium_2000x1299.png');
  GPngLarge := ReadAllBytes(IncludeTrailingPathDelimiter(BaseDir) + 'snapshot' + DirectorySeparator + 'snapshot_large_3600x2338.png');
end;

procedure FreeFixtures;
var
  I: Integer;
begin
  for I := 0 to High(GVideoFixtures) do
    FreeAndNil(GVideoFixtures[I].PrecomputedObj);
end;

function MakeToolDef(const AName, ADesc, AInputSchema, AOutputSchema: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('name', AName);
  Result.Add('description', ADesc);
  Result.Add('inputSchema', GetJSON(AInputSchema));
  if AOutputSchema <> '' then
    Result.Add('outputSchema', GetJSON(AOutputSchema));
end;

procedure RegisterTools(AServer: TMCPServer; const AMode: string);
var
  ClipInfoIn: string;
begin
  AServer.RegisterTool('greet', 'Greet a person by name',
    ObjectSchema.AddString('name', 'Name to greet'),
    GreetHandler).ReadOnlyHint;

  if AMode = 'greet' then
    Exit;

  // Typed search (TSearchArgs + explicit fluent output builder)
  AServer.RegisterTool('search', 'Search the catalog',
    TSearchArgs,
    ObjectSchema
      .AddArray('items', ObjectSchema.AddString('title'))
      .AddInteger('total'),
    SearchHandler).ReadOnlyHint;

  // Video clip_info variants
  ClipInfoIn := '{"type":"object","properties":{"path":{"type":"string","description":"Path to the movie take"}},"required":["path"]}';
  AServer.RegisterTool(
    MakeToolDef('clip_info', 'Inspect a recorded take from preloaded sidecar bytes', ClipInfoIn, ClipInfoOutputSchema),
    ClipInfoPreloadedHandler).ReadOnlyHint;
  AServer.RegisterTool(
    MakeToolDef('clip_info_precomputed', 'Return precomputed clip_info answer', ClipInfoIn, ClipInfoOutputSchema),
    ClipInfoPrecomputedHandler).ReadOnlyHint;
  AServer.RegisterTool(
    MakeToolDef('clip_info_fs', 'Inspect a recorded take from disk', ClipInfoIn, ClipInfoOutputSchema),
    ClipInfoFsHandler).ReadOnlyHint;

  // Snapshot synthetic image tools
  AServer.RegisterTool('screenshot',
    'Capture a still screenshot of the simulated display',
    '{"type":"object","properties":{' +
    '"format":{"type":"string","enum":["png","jpeg"],"default":"png","description":"Image encoding; default png."},' +
    '"maxWidth":{"type":"integer","minimum":1,"description":"Optional width bound in pixels, at least 1."},' +
    '"maxHeight":{"type":"integer","minimum":1,"description":"Optional height bound in pixels, at least 1."},' +
    '"display":{"type":"string","default":"primary","description":"primary (default) or all."},' +
    '"trace_id":{"type":"string","default":"default","description":"Benchmark trace isolation key."}' +
    '}}',
    ScreenshotHandler).ReadOnlyHint;

  AServer.RegisterTool('click',
    'Click at a point in image or native coordinates on the simulated display',
    '{"type":"object","properties":{' +
    '"px":{"type":"integer","description":"X in the chosen space."},' +
    '"py":{"type":"integer","description":"Y in the chosen space."},' +
    '"button":{"type":"string","enum":["left","right","middle"],"default":"left","description":"Mouse button; default left."},' +
    '"space":{"type":"string","enum":["image","native"],"default":"image","description":"Pixel space of px/py."},' +
    '"then_screenshot":{"type":"boolean","default":true,"description":"Return a fresh screenshot after the action; default true."},' +
    '"settle_ms":{"type":"integer","minimum":0,"maximum":5000,"description":"Optional settle wait in ms (0..5000)."},' +
    '"trace_id":{"type":"string","default":"default","description":"Benchmark trace isolation key."}' +
    '},"required":["px","py"]}',
    ClickHandler);
end;

var
  Mode, Transport: string;
  Port: Word;
  I: Integer;
  Server: TMCPServer;
  HttpServer: TMCPHTTPServer;
begin
  GInvariant := InitInvariantFormat;
  GTraceLock := TCriticalSection.Create;
  Mode := 'full';
  Transport := 'stdio';
  Port := 0;
  GFixturesDir := '';

  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '--mode') and (I < ParamCount) then
    begin
      Mode := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if (ParamStr(I) = '--transport') and (I < ParamCount) then
    begin
      Transport := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if (ParamStr(I) = '--port') and (I < ParamCount) then
    begin
      Port := Word(StrToIntDef(ParamStr(I + 1), 0));
      Inc(I, 2);
    end
    else if (ParamStr(I) = '--fixtures') and (I < ParamCount) then
    begin
      GFixturesDir := ParamStr(I + 1);
      Inc(I, 2);
    end
    else
      Inc(I);
  end;

  try
    if (Mode <> 'greet') and (GFixturesDir <> '') then
      LoadFixtures(GFixturesDir);

    Server := TMCPServer.Create('bench-pascal', '@SDK_VERSION@');
    try
      RegisterTools(Server, Mode);

      if Transport = 'http' then
      begin
        HttpServer := TMCPHTTPServer.Create(Server);
        try
          HttpServer.Address := '127.0.0.1';
          HttpServer.Port := Port;
          HttpServer.EndpointPath := '/mcp';
          HttpServer.Run;
        finally
          HttpServer.Free;
        end;
      end
      else
        RunMCPStdioServer(Server);
    finally
      Server.Free;
    end;
  finally
    FreeFixtures;
    GTraceLock.Free;
  end;
end.
