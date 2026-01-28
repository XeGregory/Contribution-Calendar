unit UContrib;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants,
  System.Classes, Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.ExtCtrls, System.DateUtils, System.Math, System.Types,
  Winapi.GDIPAPI, Winapi.GDIPOBJ;

type
  TContribArray = array of Integer;

  TForm1 = class(TForm)
    PaintBox1: TPaintBox;
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure PaintBox1Paint(Sender: TObject);
    procedure PaintBox1MouseMove(Sender: TObject; Shift: TShiftState;
      X, Y: Integer);
    procedure PaintBox1MouseLeave(Sender: TObject);
    procedure FormResize(Sender: TObject);
  private
    FGdiPlusToken: ULONG_PTR;
    FContribData: TContribArray;
    FStartDate: TDateTime;
    FCacheBitmap: TGPBitmap;
    FCacheSize: TSize;
    FHoverIndex: Integer;
    FNeedRedrawCache: Boolean;
    procedure InitGDIPlus;
    procedure ShutdownGDIPlus;
    function GenerateTestData(ADays: Integer): TContribArray;
    function ValueToLevel(Value, MaxValue: Integer): Integer;
    procedure DrawContributionCalendarToGraphics(g: TGPGraphics;
      const Data: TContribArray; AStartDate: TDateTime; ARect: TRect;
      HoverIndex: Integer);
    procedure UpdateCacheIfNeeded;
    function HitTestCell(const ARect: TRect; X, Y: Integer;
      out ADate: TDateTime; out AValue: Integer; out AIndex: Integer): Boolean;
  end;

var
  Form1: TForm1;

implementation

{$R *.dfm}

const
  GitHubPalette: array [0 .. 4] of Cardinal = ($FFEBEDF0, // 0
    $FF9BE9A8, $FF40C463, $FF30A14E, $FF216E39);

const
  FixedCellSize = 16;
  FixedGap = 2;

type
  TGPPointF = record
    X, Y: Single;
  end;

  { ---------- GDI+ init/shutdown ---------- }

procedure TForm1.InitGDIPlus;
var
  StartupInput: TGdiplusStartupInput;
  Status: TStatus;
begin
  StartupInput.GdiplusVersion := 1;
  StartupInput.DebugEventCallback := nil;
  StartupInput.SuppressBackgroundThread := False;
  StartupInput.SuppressExternalCodecs := False;
  FGdiPlusToken := 0;
  Status := GdiplusStartup(FGdiPlusToken, @StartupInput, nil);
  if Status <> Ok then
    raise Exception.CreateFmt('GDI+ initialization failed (code %d)',
      [Integer(Status)]);
end;

procedure TForm1.ShutdownGDIPlus;
begin
  if FGdiPlusToken <> 0 then
  begin
    GdiplusShutdown(FGdiPlusToken);
    FGdiPlusToken := 0;
  end;
end;

{ ---------- Test data / helpers ---------- }

function TForm1.GenerateTestData(ADays: Integer): TContribArray;
var
  i: Integer;
begin
  Randomize;
  SetLength(Result, ADays);
  for i := 0 to ADays - 1 do
    Result[i] := Random(12);
end;

function TForm1.ValueToLevel(Value, MaxValue: Integer): Integer;
var
  lvl: Double;
begin
  if MaxValue <= 0 then
    Exit(0);
  if Value <= 0 then
    Exit(0);
  lvl := (Value / MaxValue) * 4.0;
  Result := Min(4, Max(1, Ceil(lvl)));
end;

procedure TForm1.DrawContributionCalendarToGraphics(g: TGPGraphics;
  const Data: TContribArray; AStartDate: TDateTime; ARect: TRect;
  HoverIndex: Integer);
var
  brush: TGPSolidBrush;
  pen: TGPPen;
  font, legendFont: TGPFont;
  sf, sfCenter: TGPStringFormat;
  i, days, maxVal, weeks, firstWeekOffset: Integer;
  cellSize, gap, leftMargin, baseTop, monthLabelHeight, monthLabelMargin,
    monthLabelBottomMargin, topMargin: Integer;
  col, row: Integer;
  dt: TDateTime;
  rectF, textRect, shRect: TGPRectF;
  paletteIndex: Integer;
  shortMonths: array [1 .. 12] of string;
  gridHeight: Integer;
  radius: Single;
  isHover: Boolean;
  path: TGPGraphicsPath;
  shadowBrush: TGPSolidBrush;
  colCount: Integer;
  contentWidth, contentHeight: Integer;
  startX, startY: Integer;
  shownMonth: array [1 .. 12] of Boolean;
  firstVisibleIndexForMonth: array [1 .. 12] of Integer;
  idx: Integer;
begin
  days := Length(Data);
  if days = 0 then
    Exit;

  maxVal := 0;
  for i := 0 to days - 1 do
    if Data[i] > maxVal then
      maxVal := Data[i];

  firstWeekOffset := (DayOfWeek(AStartDate) + 6) mod 7;
  weeks := Ceil((days + firstWeekOffset) / 7);
  colCount := weeks;

  leftMargin := 8;
  baseTop := 6;
  monthLabelHeight := 20;
  monthLabelMargin := 8;
  monthLabelBottomMargin := 12;

  cellSize := FixedCellSize;
  gap := FixedGap;

  gridHeight := 7 * cellSize + 6 * gap;

  contentWidth := (weeks * (cellSize + gap) - gap);
  contentHeight := monthLabelHeight + monthLabelMargin + monthLabelBottomMargin
    + gridHeight + 12 + cellSize;

  startX := Max(0, (ARect.Width - contentWidth) div 2);
  startY := Max(0, (ARect.Height - contentHeight) div 2);

  topMargin := startY + baseTop + monthLabelHeight + monthLabelMargin +
    monthLabelBottomMargin;

  radius := 0;

  g.SetSmoothingMode(SmoothingModeHighQuality);
  g.SetTextRenderingHint(TextRenderingHintClearTypeGridFit);
  g.Clear(MakeColor(255, 255, 255, 255));

  font := TGPFont.Create('Segoe UI', Max(8, Round(cellSize * 0.45)));
  legendFont := TGPFont.Create('Segoe UI', Max(7, Round(cellSize * 0.38)));

  sf := TGPStringFormat.Create;
  sf.SetAlignment(StringAlignmentNear);
  sf.SetLineAlignment(StringAlignmentNear);

  sfCenter := TGPStringFormat.Create;
  sfCenter.SetAlignment(StringAlignmentCenter);
  sfCenter.SetLineAlignment(StringAlignmentCenter);

  for i := 1 to 12 do
    shortMonths[i] := FormatSettings.ShortMonthNames[i];

  for i := 1 to 12 do
  begin
    shownMonth[i] := False;
    firstVisibleIndexForMonth[i] := -1;
  end;

  for i := 0 to days - 1 do
  begin
    dt := AStartDate + i;
    idx := MonthOf(dt);
    if (firstVisibleIndexForMonth[idx] = -1) then
      firstVisibleIndexForMonth[idx] := i;
  end;

  for i := 1 to 12 do
  begin
    if firstVisibleIndexForMonth[i] = -1 then
      Continue;
    if not shownMonth[i] then
    begin
      idx := firstVisibleIndexForMonth[i];
      col := (idx + firstWeekOffset) div 7;
      textRect.X := startX + col * (cellSize + gap);
      textRect.Y := startY + baseTop;
      textRect.Width := Max(cellSize * 3, cellSize * 6);
      textRect.Height := monthLabelHeight;
      brush := TGPSolidBrush.Create(MakeColor(255, 0, 0, 0));
      try
        g.DrawString(PWideChar(WideString(shortMonths[i])), -1, font, textRect,
          sfCenter, brush);
      finally
        brush.Free;
      end;
      shownMonth[i] := True;
    end;
  end;

  for i := 0 to days - 1 do
  begin
    dt := AStartDate + i;
    col := (i + firstWeekOffset) div 7;
    row := (DayOfWeek(dt) + 6) mod 7;

    rectF.X := startX + col * (cellSize + gap);
    rectF.Y := topMargin + row * (cellSize + gap);
    rectF.Width := cellSize;
    rectF.Height := cellSize;

    paletteIndex := ValueToLevel(Data[i], maxVal);
    isHover := (i = HoverIndex);

    brush := TGPSolidBrush.Create(GitHubPalette[paletteIndex]);
    try
      g.FillRectangle(brush, rectF);
    finally
      brush.Free;
    end;

    if isHover then
    begin
      shadowBrush := TGPSolidBrush.Create(MakeColor(80, 0, 0, 0));
      try
        shRect.X := rectF.X + 1.5;
        shRect.Y := rectF.Y + 1.5;
        shRect.Width := rectF.Width;
        shRect.Height := rectF.Height;
        g.FillRectangle(shadowBrush, shRect);
      finally
        shadowBrush.Free;
      end;
      pen := TGPPen.Create(MakeColor(255, 60, 120, 215), 1.6);
      try
        g.DrawRectangle(pen, rectF.X, rectF.Y, rectF.Width, rectF.Height);
      finally
        pen.Free;
      end;
    end;
  end;

  pen := TGPPen.Create(MakeColor(255, 255, 255, 255), 1);
  try
    for col := 0 to colCount - 1 do
    begin
      var
      X := startX + col * (cellSize + gap) - gap div 2;
      g.DrawLine(pen, X, topMargin - 2, X, topMargin + gridHeight + 2);
    end;
  finally
    pen.Free;
  end;

  font.Free;
  legendFont.Free;
  sf.Free;
  sfCenter.Free;
end;

{ ---------- Cache management ---------- }

procedure TForm1.UpdateCacheIfNeeded;
var
  g: TGPGraphics;
begin
  if (FCacheBitmap = nil) or (FCacheSize.cx <> PaintBox1.Width) or
    (FCacheSize.cy <> PaintBox1.Height) or FNeedRedrawCache then
  begin
    if Assigned(FCacheBitmap) then
      FCacheBitmap.Free;
    if (PaintBox1.Width <= 0) or (PaintBox1.Height <= 0) then
      Exit;
    FCacheBitmap := TGPBitmap.Create(PaintBox1.Width, PaintBox1.Height,
      PixelFormat32bppARGB);
    FCacheSize.cx := PaintBox1.Width;
    FCacheSize.cy := PaintBox1.Height;
    g := TGPGraphics.Create(FCacheBitmap);
    try
      DrawContributionCalendarToGraphics(g, FContribData, FStartDate,
        PaintBox1.ClientRect, FHoverIndex);
    finally
      g.Free;
    end;
    FNeedRedrawCache := False;
  end;
end;

{ ---------- Hit test ---------- }

function TForm1.HitTestCell(const ARect: TRect; X, Y: Integer;
  out ADate: TDateTime; out AValue: Integer; out AIndex: Integer): Boolean;
var
  days, firstWeekOffset, weeks, i: Integer;
  cellSize, gap, leftMargin, baseTop, monthLabelHeight, monthLabelMargin,
    monthLabelBottomMargin, topMargin: Integer;
  col, row: Integer;
  rect: TRect;
  dt: TDateTime;
  startX, startY, gridHeight: Integer;
begin
  Result := False;
  AIndex := -1;
  days := Length(FContribData);
  if days = 0 then
    Exit;

  firstWeekOffset := (DayOfWeek(FStartDate) + 6) mod 7;
  weeks := Ceil((days + firstWeekOffset) / 7);

  leftMargin := 8;
  baseTop := 6;
  monthLabelHeight := 20;
  monthLabelMargin := 8;
  monthLabelBottomMargin := 12;

  cellSize := FixedCellSize;
  gap := FixedGap;
  gridHeight := 7 * cellSize + 6 * gap;

  startX := Max(0, (ARect.Width - (weeks * (cellSize + gap) - gap)) div 2);
  startY := Max(0, (ARect.Height - (monthLabelHeight + monthLabelMargin +
    monthLabelBottomMargin + gridHeight + 12 + cellSize)) div 2);

  topMargin := startY + baseTop + monthLabelHeight + monthLabelMargin +
    monthLabelBottomMargin;

  for i := 0 to days - 1 do
  begin
    dt := FStartDate + i;
    col := (i + firstWeekOffset) div 7;
    row := (DayOfWeek(dt) + 6) mod 7;
    rect.Left := startX + col * (cellSize + gap);
    rect.Top := topMargin + row * (cellSize + gap);
    rect.Right := rect.Left + cellSize;
    rect.Bottom := rect.Top + cellSize;
    if (X >= rect.Left) and (X <= rect.Right) and (Y >= rect.Top) and
      (Y <= rect.Bottom) then
    begin
      ADate := dt;
      AValue := FContribData[i];
      AIndex := i;
      Exit(True);
    end;
  end;
end;

{ ---------- Events ---------- }

procedure TForm1.FormCreate(Sender: TObject);
var
  YearToShow: Word;
  DaysInYear: Integer;
begin
  InitGDIPlus;
  YearToShow := YearOf(Date);

  FStartDate := EncodeDate(YearToShow, 1, 1);
  if IsLeapYear(YearToShow) then
    DaysInYear := 366
  else
    DaysInYear := 365;

  FContribData := GenerateTestData(DaysInYear);

  PaintBox1.Align := alClient;
  PaintBox1.ShowHint := True;
  FCacheBitmap := nil;
  FCacheSize.cx := 0;
  FCacheSize.cy := 0;
  FHoverIndex := -1;
  FNeedRedrawCache := True;
  PaintBox1.OnMouseLeave := PaintBox1MouseLeave;
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  if Assigned(FCacheBitmap) then
    FCacheBitmap.Free;
  ShutdownGDIPlus;
end;

procedure TForm1.FormResize(Sender: TObject);
begin
  FNeedRedrawCache := True;
  PaintBox1.Invalidate;
end;

procedure TForm1.PaintBox1Paint(Sender: TObject);
var
  g: TGPGraphics;
begin
  UpdateCacheIfNeeded;
  if Assigned(FCacheBitmap) then
  begin
    g := TGPGraphics.Create(PaintBox1.Canvas.Handle);
    try
      g.DrawImage(FCacheBitmap, 0, 0);
    finally
      g.Free;
    end;
  end
  else
  begin
    g := TGPGraphics.Create(PaintBox1.Canvas.Handle);
    try
      DrawContributionCalendarToGraphics(g, FContribData, FStartDate,
        PaintBox1.ClientRect, FHoverIndex);
    finally
      g.Free;
    end;
  end;
end;

procedure TForm1.PaintBox1MouseMove(Sender: TObject; Shift: TShiftState;
  X, Y: Integer);
var
  dt: TDateTime;
  val: Integer;
  idx: Integer;
  s: string;
  p: TPoint;
begin
  if HitTestCell(PaintBox1.ClientRect, X, Y, dt, val, idx) then
  begin
    if FHoverIndex <> idx then
    begin
      FHoverIndex := idx;
      FNeedRedrawCache := True;
      PaintBox1.Invalidate;
    end;
    s := FormatDateTime('dddd, d mmmm yyyy', dt, FormatSettings) + ' : ' +
      IntToStr(val) + ' contribution';
    if val <> 1 then
      s := s + 's';
    PaintBox1.Hint := s;
    p := PaintBox1.ClientToScreen(Point(X + 16, Y + 16));
    Application.ActivateHint(p);
  end
  else
  begin
    if FHoverIndex <> -1 then
    begin
      FHoverIndex := -1;
      FNeedRedrawCache := True;
      PaintBox1.Invalidate;
    end;
    PaintBox1.Hint := '';
    Application.HideHint;
  end;
end;

procedure TForm1.PaintBox1MouseLeave(Sender: TObject);
begin
  if FHoverIndex <> -1 then
  begin
    FHoverIndex := -1;
    FNeedRedrawCache := True;
    PaintBox1.Invalidate;
  end;
  PaintBox1.Hint := '';
  Application.HideHint;
end;

end.
