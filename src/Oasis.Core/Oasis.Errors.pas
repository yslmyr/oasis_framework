unit Oasis.Errors;

{ Oasis framework - exception hierarchy. Aggregated failures store message
  strings (not Exception objects) to avoid object-lifetime headaches. }

interface

uses
  System.SysUtils;

type
  EOasisError = class(Exception);

  EOasisServiceNotFound = class(EOasisError);
  { Base for aggregated multi-failure errors (dispose / event dispatch). }
  EOasisAggregateError = class abstract (EOasisError)
  strict private
    FMessages: TArray<string>;
  protected
    constructor Create(const AIntro: string; const AMessages: TArray<string>);
  public
    property Messages: TArray<string> read FMessages;
  end;

  EOasisDisposeError = class(EOasisAggregateError)
  public
    constructor Create(const AMessages: TArray<string>);
  end;

  EOasisEventError = class(EOasisAggregateError)
  public
    constructor Create(const AMessages: TArray<string>);
  end;

  EOasisLoaderError = class(EOasisError);

  { DI: [Inject] field scan/populate failures (declaration or runtime). }
  EOasisInjectError = class(EOasisError);
  { DI: service factory raised / circular lazy build / bridge resolve failure. }
  EOasisServiceFactoryError = class(EOasisError);

  { Accumulates non-fatal errors across multi-step operations (teardown,
    event dispatch) while preserving exception class names. }
  TOasisErrorBag = record
  strict private
    FMessages: TArray<string>;
    FCount: Integer;
  public
    procedure Add(const AMessage: string); overload;
    procedure Add(const E: Exception); overload;
    function  HasErrors: Boolean;
    function  ToArray: TArray<string>;
  end;

implementation

{ EOasisAggregateError }

constructor EOasisAggregateError.Create(const AIntro: string;
  const AMessages: TArray<string>);
var
  LBuilder: TStringBuilder;
  LMsg: string;
begin
  LBuilder := TStringBuilder.Create;
  try
    LBuilder.Append(AIntro);
    for LMsg in AMessages do
      LBuilder.Append(#10).Append('  - ').Append(LMsg);
    inherited Create(LBuilder.ToString);
  finally
    LBuilder.Free;
  end;
  FMessages := Copy(AMessages);
end;

{ EOasisDisposeError }

constructor EOasisDisposeError.Create(const AMessages: TArray<string>);
begin
  inherited Create('One or more disposers raised during teardown:', AMessages);
end;

{ EOasisEventError }

constructor EOasisEventError.Create(const AMessages: TArray<string>);
begin
  inherited Create('One or more event listeners raised:', AMessages);
end;

{ TOasisErrorBag }

procedure TOasisErrorBag.Add(const AMessage: string);
begin
  if FCount = Length(FMessages) then
  begin
    if Length(FMessages) = 0 then
      SetLength(FMessages, 4)
    else
      SetLength(FMessages, Length(FMessages) * 2);
  end;
  FMessages[FCount] := AMessage;
  Inc(FCount);
end;

procedure TOasisErrorBag.Add(const E: Exception);
begin
  if E <> nil then
    Add(E.ClassName + ': ' + E.Message);
end;

function TOasisErrorBag.HasErrors: Boolean;
begin
  Result := FCount > 0;
end;

function TOasisErrorBag.ToArray: TArray<string>;
begin
  Result := Copy(FMessages, 0, FCount);
end;

end.
