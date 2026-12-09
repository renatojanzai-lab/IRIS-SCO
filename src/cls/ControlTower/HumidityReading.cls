Include %occStatus

Class ControlTower.HumidityReading Extends %Persistent
{

Property readingId As %String(MAXLEN = 128) [ Required ];

Property observedAt As %TimeStamp [ Required ];

Property locationId As %String(MAXLEN = 128) [ Required ];

Property zone As %String(MAXLEN = 128) [ Required ];

Property humidity As %Double [ Required ];

Property source As %String(MAXLEN = 256) [ Required ];

Index ReadingIdIndex On readingId [ Unique ];

Index ObservedAtIndex On observedAt;

Method AsJSON() As %DynamicObject
{
    set result = {}
    set result.id = ..readingId
    set result.timestamp = $TRANSLATE(..observedAt, " ", "T")
    set result.location = ..locationId
    set result.zone = ..zone
    set result.humidity = ..humidity
    set result.source = ..source
    quit result
}

ClassMethod Latest() As ControlTower.HumidityReading
{
    set statement = ##class(%SQL.Statement).%New()
    set statement.%SelectMode = 1
    set sc = statement.%Prepare("SELECT TOP 1 %ID AS id FROM ControlTower.HumidityReading ORDER BY observedAt DESC, ID DESC")
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set result = statement.%Execute()
    if result.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, result.%Message))
    if result.%Next() quit ..%OpenId(result.%Get("id"))
    quit ""
}

ClassMethod Recent(limit As %Integer = 20) As %DynamicArray
{
    if limit < 1 set limit = 20
    if limit > 100 set limit = 100
    set readings = []
    set statement = ##class(%SQL.Statement).%New()
    set statement.%SelectMode = 1
    set sc = statement.%Prepare("SELECT TOP ? %ID AS id FROM ControlTower.HumidityReading ORDER BY observedAt DESC, ID DESC")
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set result = statement.%Execute(limit)
    if result.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, result.%Message))
    while result.%Next() {
        set reading = ..%OpenId(result.%Get("id"))
        if $ISOBJECT(reading) do readings.%Push(reading.AsJSON())
    }
    set ordered = []
    for index = readings.%Size() - 1:-1:0 do ordered.%Push(readings.%Get(index))
    quit ordered
}

}
