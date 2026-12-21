unit Oasis.Errors;

{ Oasis framework - exception hierarchy. Aggregated failures store message
  strings (not Exception objects) to avoid object-lifetime headaches. }

interface

uses
  System.SysUtils;

type
  /// <summary>Base exception type for all Oasis framework errors.</summary>
  EOasisError = class(Exception);

  /// <summary>Raised when a required service GUID is not found in the registry chain.</summary>
  EOasisServiceNotFound = class(EOasisError);

  /// <summary>Base class for aggregated multi-failure errors storing formatted message strings.</summary>
  EOasisAggregateError = class abstract (EOasisError)
  strict private
    FMessages: TArray<string>;
  protected
    constructor Create(const AIntro: string; const AMessages: TArray<string>);
  public
    /// <summary>Individual failure messages captured during the aggregated operation.</summary>
    property Messages: TArray<string> read FMessages;
  end;

  /// <summary>Aggregated error raised when one or more disposers fail during scope teardown.</summary>
  EOasisDisposeError = class(EOasisAggregateError)
  public
    constructor Create(const AMessages: TArray<string>);
  end;

  /// <summary>Aggregated error raised when one or more event listeners fail during dispatch.</summary>
  EOasisEventError = class(EOasisAggregateError)
  public
    constructor Create(const AMessages: TArray<string>);
  end;

  /// <summary>Raised when plugin or package loading fails.</summary>
  EOasisLoaderError = class(EOasisError);

  /// <summary>Raised on [Inject] field scan or population failures.</summary>
  EOasisInjectError = class(EOasisError);

  /// <summary>Raised when a service factory fails, returns nil, or triggers circular lazy initialization.</summary>
  EOasisServiceFactoryError = class(EOasisError);

  /// <summary>Accumulates non-fatal error messages across multi-step operations while preserving exception class names.</summary>
  TOasisErrorBag = record
  strict private
    FMessages: TArray<string>;
    FCount: Integer;
  public
    /// <summary>Appends a raw error message to the bag.</summary>
    procedure Add(const AMessage: string); overload;
    /// <summary>Appends an exception as 'ClassName: Message' if E is non-nil.</summary>
    procedure Add(const E: Exception); overload;
    /// <summary>Returns True if at least one error has been recorded.</summary>
    function  HasErrors: Boolean;
    /// <summary>Returns a copy of all recorded error messages.</summary>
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
