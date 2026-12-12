Include %occStatus

Class ControlTower.Humidity
{

Parameter REPLAYFILE = "/external/controltower-data/humidity_readings.csv";

ClassMethod Ingest(readingId As %String, observedAt As %String, locationId As %String, zone As %String, humidity As %Double, source As %String) As %DynamicObject
{
    set result = {}
    set result.ok = 0
    set result.errorCode = "INGEST_ERROR"
    set result.readingId = readingId
    set result.readingSaved = 0
    set result.duplicate = 0
    set result.issueRequired = 0
    set ret = result
    try {
        set readingId = $ZSTRIP(readingId, "<>W")
        set locationId = $ZSTRIP(locationId, "<>W")
        set zone = $ZSTRIP(zone, "<>W")
        set source = $ZSTRIP(source, "<>W")
        if readingId = "" {
            set result.errorCode = "INVALID_READING", result.error = "readingId is required."
            set ret = result
            quit
        }
        if locationId = "" {
            set result.errorCode = "INVALID_READING", result.error = "locationId is required."
            set ret = result
            quit
        }
        if zone = "" {
            set result.errorCode = "INVALID_READING", result.error = "zone is required."
            set ret = result
            quit
        }
        if source = "" {
            set result.errorCode = "INVALID_READING", result.error = "source is required."
            set ret = result
            quit
        }
        if '$ISVALIDNUM(humidity) {
            set result.errorCode = "INVALID_READING", result.error = "humidity must be numeric."
            set ret = result
            quit
        }
        set humidity = +humidity
        if humidity < 0 || humidity > 100 {
            set result.errorCode = "INVALID_READING", result.error = "humidity must be between 0 and 100."
            set ret = result
            quit
        }
        set observedAt = ..NormalizeTimestamp(observedAt)
        if observedAt = "" {
            set result.errorCode = "INVALID_READING", result.error = "observedAt must be an ISO date and time."
            set ret = result
            quit
        }

        set reading = ##class(ControlTower.HumidityReading).ReadingIdIndexOpen(readingId)
        if $ISOBJECT(reading) {
            set result.duplicate = 1
        } else {
            set reading = ##class(ControlTower.HumidityReading).%New()
            set reading.readingId = readingId
            set reading.observedAt = observedAt
            set reading.locationId = locationId
            set reading.zone = zone
            set reading.humidity = humidity
            set reading.source = source
            set sc = reading.%Save()
            if $$$ISERR(sc) {
                set result.error = $SYSTEM.Status.GetErrorText(sc)
                set ret = result
                quit
            }
            set result.readingSaved = 1
        }
        set result.readingId = reading.readingId
        set result.reading = reading.AsJSON()
        set threshold = ##class(ControlTower.Parameters).HumidityThreshold()
        set result.threshold = threshold
        if reading.humidity < threshold {
            set result.ok = 1
            set ret = result
            quit
        }

        set result.issueRequired = 1
        set issueResult = ..EnsureIssue(reading)
        set result.issue = issueResult
        if 'issueResult.ok {
            set result.error = issueResult.error
            set ret = result
            quit
        }
        set result.ok = 1
    } catch ex {
        set result.error = $SYSTEM.Status.GetErrorText(ex.AsStatus())
        set ret = result
    }
    quit ret
}

ClassMethod EnsureIssue(reading As ControlTower.HumidityReading) As %DynamicObject [ Private ]
{
    set day = $EXTRACT(reading.observedAt, 1, 10)
    set uid = "CT-HUM-" _ reading.readingId
    set result = {}
    set result.ok = 0
    set result.created = 0
    set result.uid = uid
    set locked = 0
    set ret = result
    try {
        LOCK +^ControlTower.HumidityIssue(uid):10
        if '$TEST {
            set result.errorCode = "LOCK_TIMEOUT", result.error = "Could not serialize humidity issue creation."
            set ret = result
            quit
        }
        set locked = 1
        set id = "", status = ""
        &sql(SELECT %ID, %EXACT(status) INTO :id, :status FROM SC_Data.Issue WHERE uid = :uid)
        if SQLCODE = 0 {
            set result.ok = 1, result.status = status
            LOCK -^ControlTower.HumidityIssue(uid)
            set ret = result
            quit
        }
        if SQLCODE < 0 {
            set result.errorCode = "SQL_ERROR", result.error = "Issue lookup failed with SQLCODE " _ SQLCODE _ "."
            LOCK -^ControlTower.HumidityIssue(uid)
            set ret = result
            quit
        }

        set issue = ##class(SC.Data.Issue).%New()
        set issue.uid = uid
        set issue.description = "High humidity at " _ reading.locationId _ " zone " _ reading.zone _ ": " _ (+reading.humidity) _ " percent on " _ day
        set issue.impactedObjectType = "Location"
        set issue.impactedObjectId = reading.locationId
        set issue.triggerType = "externalEvent"
        set issue.triggerObjectId = "ControlTowerHumidity"
        set issue.status = "open"
        set severity = $SELECT(reading.humidity >= 90:4, 1:3)
        set issue.severity = severity
        set issue.urgency = severity
        set data = {}
        set data.readingId = reading.readingId
        set data.observedAt = $TRANSLATE(reading.observedAt, " ", "T")
        set data.locationId = reading.locationId
        set data.zone = reading.zone
        set data.humidity = reading.humidity
        set data.threshold = ##class(ControlTower.Parameters).HumidityThreshold()
        set issue.issueData = data.%ToJSON()
        set sc = issue.%Save()
        if $$$ISERR(sc) {
            set result.errorCode = "ISSUE_SAVE_ERROR", result.error = $SYSTEM.Status.GetErrorText(sc)
            LOCK -^ControlTower.HumidityIssue(uid)
            set ret = result
            quit
        }
        set result.ok = 1, result.created = 1, result.status = "open", result.severity = severity
        LOCK -^ControlTower.HumidityIssue(uid)
    } catch ex {
        if locked LOCK -^ControlTower.HumidityIssue(uid)
        set result.errorCode = "ISSUE_SAVE_ERROR", result.error = $SYSTEM.Status.GetErrorText(ex.AsStatus())
        set ret = result
    }
    quit ret
}

ClassMethod ListRecent(limit As %Integer = 20) As %DynamicArray
{
    quit ##class(ControlTower.HumidityReading).Recent(limit)
}

ClassMethod OpenIssues() As %DynamicArray
{
    set issues = []
    set statement = ##class(%SQL.Statement).%New()
    set statement.%SelectMode = 1
    set sql = "SELECT uid, description, impactedObjectId, status, severity, urgency, issueData "
    set sql = sql _ "FROM SC_Data.Issue WHERE triggerType = ? AND triggerObjectId = ? AND status = ? "
    set sql = sql _ "ORDER BY severity DESC, ID"
    set sc = statement.%Prepare(sql)
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set result = statement.%Execute("externalEvent", "ControlTowerHumidity", "open")
    if result.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, result.%Message))
    while result.%Next() {
        set issue = {}
        set issue.uid = result.%Get("uid")
        set issue.description = result.%Get("description")
        set issue.locationId = result.%Get("impactedObjectId")
        set issue.status = result.%Get("status")
        set issue.severity = +result.%Get("severity")
        set issue.urgency = +result.%Get("urgency")
        set issue.issueData = result.%Get("issueData")
        do issues.%Push(issue)
    }
    quit issues
}

ClassMethod Summary(limit As %Integer = 100) As %DynamicObject
{
    set result = {}
    set result.mode = "live"
    set result.source = "LIVE SCO"
    set result.threshold = ##class(ControlTower.Parameters).HumidityThreshold()
    set result.thresholds = {"warning": (##class(ControlTower.Parameters).HumidityThreshold()), "critical": 90}
    set result.readings = ..ListRecent(limit)
    set result.issues = ..Issues()
    set result.zones = []
    set statement = ##class(%SQL.Statement).%New()
    set sc = statement.%Prepare("SELECT DISTINCT zone FROM ControlTower.HumidityReading ORDER BY zone")
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set rows = statement.%Execute()
    if rows.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, rows.%Message))
    while rows.%Next() {
        do result.zones.%Push(rows.%Get("zone"))
    }
    set result.addedReadings = 0
    set result.addedIssues = 0
    do result.%Set("replayed", (result.readings.%Size() > 0), "boolean")
    quit result
}

ClassMethod Issues() As %DynamicArray
{
    set issues = []
    set statement = ##class(%SQL.Statement).%New()
    set statement.%SelectMode = 1
    set sql = "SELECT uid, description, impactedObjectId, status, severity, issueData, resolutionNote "
    set sql = sql _ "FROM SC_Data.Issue WHERE triggerType = ? AND triggerObjectId = ? ORDER BY ID DESC"
    set sc = statement.%Prepare(sql)
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set rows = statement.%Execute("externalEvent", "ControlTowerHumidity")
    if rows.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, rows.%Message))
    while rows.%Next() {
        set data = {}
        set raw = rows.%Get("issueData")
        if raw '= "" {
            try {
                set parsed = ##class(%DynamicObject).%FromJSON(raw)
                if $ISOBJECT(parsed) set data = parsed
            } catch {
            }
        }
        set issue = {}
        set issue.uid = rows.%Get("uid")
        set issue.readingId = data.%Get("readingId")
        set issue.zone = data.%Get("zone")
        set issue.location = data.%Get("locationId")
        if issue.location = "" set issue.location = rows.%Get("impactedObjectId")
        set issue.humidity = +data.%Get("humidity")
        set issue.severity = $SELECT(+rows.%Get("severity") >= 4:"critical", 1:"high")
        set issue.status = $SELECT($ZCONVERT(rows.%Get("status"), "L") = "closed":"Closed", 1:"Open")
        set issue.comment = rows.%Get("resolutionNote")
        set issue.createdAt = data.%Get("observedAt")
        set issue.closedAt = data.%Get("closedAt")
        set issue.message = rows.%Get("description")
        do issues.%Push(issue)
    }
    quit issues
}

ClassMethod FindIssue(uid As %String) As %DynamicObject [ Private ]
{
    set issues = ..Issues()
    for index = 0:1:issues.%Size() - 1 {
        set issue = issues.%Get(index)
        if issue.uid = uid quit issue
    }
    quit {}
}

ClassMethod Replay() As %DynamicObject
{
    set result = {}
    set result.ok = 0
    set result.path = ..#REPLAYFILE
    set result.total = 0, result.saved = 0, result.duplicates = 0
    set result.issuesCreated = 0, result.failed = 0
    set result.errors = []
    set ret = result
    try {
        if '##class(%File).Exists(..#REPLAYFILE) {
            set result.errorCode = "FILE_NOT_FOUND", result.error = "Humidity replay file was not found."
            set ret = result
            quit
        }
        set stream = ##class(%Stream.FileCharacter).%New()
        set sc = stream.LinkToFile(..#REPLAYFILE)
        if $$$ISERR(sc) {
            set result.errorCode = "FILE_ERROR", result.error = $SYSTEM.Status.GetErrorText(sc)
            set ret = result
            quit
        }
        if stream.AtEnd {
            set result.errorCode = "INVALID_CSV", result.error = "Humidity replay file is empty."
            set ret = result
            quit
        }
        set header = $TRANSLATE(stream.ReadLine(), $C(13), "")
        if header '= "readingId,observedAt,locationId,zone,humidity,source" {
            set result.errorCode = "INVALID_CSV", result.error = "Humidity replay CSV header does not match the required schema."
            set ret = result
            quit
        }
        set lineNumber = 1
        while 'stream.AtEnd {
            set line = $TRANSLATE(stream.ReadLine(), $C(13), "")
            set lineNumber = lineNumber + 1
            if $ZSTRIP(line, "<>W") = "" continue
            set result.total = result.total + 1
            set fields = ..ParseCSVLine(line)
            if $LISTLENGTH(fields) '= 6 {
                set result.failed = result.failed + 1
                do result.errors.%Push({"line": (lineNumber), "error": "Expected six CSV fields."})
                continue
            }
            set one = ..Ingest($LIST(fields, 1), $LIST(fields, 2), $LIST(fields, 3), $LIST(fields, 4), $LIST(fields, 5), $LIST(fields, 6))
            if one.ok {
                set result.saved = result.saved + one.readingSaved
                set result.duplicates = result.duplicates + one.duplicate
                if one.issueRequired {
                    if one.issue.created set result.issuesCreated = result.issuesCreated + 1
                }
            } else {
                set result.failed = result.failed + 1
                do result.errors.%Push({"line": (lineNumber), "readingId": ($LIST(fields, 1)), "error": (one.error)})
            }
        }
        if result.failed = 0 {
            set summary = ..Summary(100)
            set summary.ok = 1
            set summary.source = "CSV REPLAY / LIVE SCO"
            set summary.addedReadings = result.saved
            set summary.addedIssues = result.issuesCreated
            set summary.total = result.total
            set summary.saved = result.saved
            set summary.duplicates = result.duplicates
            set summary.issuesCreated = result.issuesCreated
            set summary.failed = 0
            set ret = summary
            quit
        }
    } catch ex {
        set result.errorCode = "REPLAY_ERROR", result.error = $SYSTEM.Status.GetErrorText(ex.AsStatus())
        set ret = result
    }
    quit ret
}

ClassMethod ParseCSVLine(line As %String) As %List [ Private ]
{
    set fields = "", value = "", quoted = 0
    for position = 1:1:$LENGTH(line) {
        set char = $EXTRACT(line, position)
        if quoted {
            if char = """" {
                if $EXTRACT(line, position + 1) = """" {
                    set value = value _ """", position = position + 1
                } else {
                    set quoted = 0
                }
            } else {
                set value = value _ char
            }
        } else {
            if char = "," {
                set fields = fields _ $LISTBUILD(value), value = ""
            } elseif char = """", value = "" {
                set quoted = 1
            } else {
                set value = value _ char
            }
        }
    }
    set fields = fields _ $LISTBUILD(value)
    quit fields
}

ClassMethod Live() As %DynamicObject
{
    set weather = ##class(%DynamicObject).%FromJSON(..FetchWeather())
    if 'weather.ok quit weather
    set observedAt = weather.observedAt
    set readingId = "OPEN-METEO-HARRISBURG-" _ $TRANSLATE(observedAt, ": ", "")
    set ingest = ..Ingest(readingId, observedAt, ##class(ControlTower.Parameters).DefaultLocation(), "OUTDOOR", weather.humidity, "Open-Meteo")
    if 'ingest.ok quit ingest
    set result = ..Summary(100)
    set result.ok = 1
    set result.provider = "Open-Meteo"
    set result.source = "Open-Meteo / LIVE SCO"
    set result.addedReadings = ingest.readingSaved
    set result.addedIssues = 0
    if ingest.issueRequired {
        if ingest.issue.created set result.addedIssues = 1
    }
    quit result
}

ClassMethod FetchWeather() As %String [ Language = python, Private ]
{
    import json
    from urllib.request import Request, urlopen

    url = "https://api.open-meteo.com/v1/forecast?latitude=40.264070&longitude=-76.795410&current=relative_humidity_2m&timezone=UTC"
    try:
        request = Request(url, headers={"Accept": "application/json", "User-Agent": "ControlTower/1.0"})
        with urlopen(request, timeout=20) as response:
            payload = json.load(response)
        current = payload.get("current")
        if not isinstance(current, dict):
            raise ValueError("The response has no current object")
        observed_at = str(current.get("time", ""))
        if not observed_at:
            raise ValueError("The response has no current time")
        humidity = float(current["relative_humidity_2m"])
        return json.dumps({"ok": True, "observedAt": observed_at, "humidity": humidity})
    except Exception as exc:
        return json.dumps({"ok": False, "errorCode": "WEATHER_ERROR", "error": "Open-Meteo request failed: " + type(exc).__name__ + ": " + str(exc)})
}

ClassMethod CloseIssue(uid As %String, comment As %String) As %DynamicObject
{
    set result = {}
    set result.ok = 0
    set result.alreadyClosed = 0
    set result.uid = uid
    set ret = result
    try {
        set uid = $ZSTRIP(uid, "<>W"), comment = $ZSTRIP(comment, "<>W")
        if uid = "" || comment = "" {
            set result.errorCode = "INVALID_REQUEST", result.error = "uid and comment are required."
            set ret = result
            quit
        }
        set comment = $EXTRACT(comment, 1, 1000)
        set id = "", currentStatus = ""
        &sql(SELECT %ID, %EXACT(status) INTO :id, :currentStatus FROM SC_Data.Issue WHERE uid = :uid AND triggerType = 'externalEvent' AND triggerObjectId = 'ControlTowerHumidity')
        if SQLCODE = 100 {
            set result.errorCode = "NOT_FOUND", result.notFound = 1, result.error = "Issue was not found."
            set ret = result
            quit
        }
        if SQLCODE < 0 {
            set result.errorCode = "SQL_ERROR", result.error = "Issue lookup failed with SQLCODE " _ SQLCODE _ "."
            set ret = result
            quit
        }
        if $ZCONVERT(currentStatus, "L") = "closed" {
            set result.ok = 1, result.alreadyClosed = 1, result.status = "Closed"
            set result.issue = ..FindIssue(uid)
            set result.humidity = ..Summary(100)
            set ret = result
            quit
        }
        set issue = ##class(SC.Data.Issue).%OpenId(id)
        if '$ISOBJECT(issue) {
            set result.errorCode = "NOT_FOUND", result.notFound = 1, result.error = "Issue could not be opened."
            set ret = result
            quit
        }
        set data = {}
        if issue.issueData '= "" {
            try {
                set parsed = ##class(%DynamicObject).%FromJSON(issue.issueData)
                if $ISOBJECT(parsed) set data = parsed
            } catch {
            }
        }
        set data.closedAt = $TRANSLATE($ZDATETIME($HOROLOG, 3), " ", "T")
        set issue.status = "closed"
        set issue.resolutionNote = comment
        set issue.issueData = data.%ToJSON()
        set sc = issue.%Save()
        if $$$ISERR(sc) {
            set result.errorCode = "ISSUE_SAVE_ERROR", result.error = $SYSTEM.Status.GetErrorText(sc)
            set ret = result
            quit
        }
        set actualStatus = ""
        &sql(SELECT %EXACT(status) INTO :actualStatus FROM SC_Data.Issue WHERE uid = :uid)
        if SQLCODE '= 0 || $ZCONVERT(actualStatus, "L") '= "closed" {
            set result.errorCode = "VERIFY_FAILED", result.error = "Issue save completed but closed status could not be verified."
            set ret = result
            quit
        }
        set result.ok = 1, result.uid = uid, result.status = "Closed", result.resolutionNote = comment
        set result.issue = ..FindIssue(uid)
        set result.humidity = ..Summary(100)
    } catch ex {
        set result.errorCode = "ISSUE_SAVE_ERROR", result.error = $SYSTEM.Status.GetErrorText(ex.AsStatus())
        set ret = result
    }
    quit ret
}

ClassMethod NormalizeTimestamp(value As %String) As %String [ Private ]
{
    set value = $ZSTRIP(value, "<>W")
    if value = "" quit ""
    set value = $TRANSLATE(value, "T", " ")
    if $EXTRACT(value, *) = "Z" set value = $EXTRACT(value, 1, * - 1)
    if $LENGTH(value) = 16 set value = value _ ":00"
    if value [ "." set value = $PIECE(value, ".", 1)
    set ret = ""
    try {
        set ret = $ZDATETIME($ZDATETIMEH(value, 3), 3)
        quit
    } catch {
        set ret = ""
    }
    quit ret
}

}
