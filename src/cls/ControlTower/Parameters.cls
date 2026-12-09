Class ControlTower.Parameters
{

Parameter SNAPSHOTDATE = "2026-12-11";

Parameter LOTDAYS = 21;

Parameter EXPIRYDAYS = 45;

Parameter HUMIDITYTHRESHOLD = 80;

Parameter DEFAULTLOCATION = "LOC-WARE-001";

Parameter SCOVERSION = "1.7.3";

ClassMethod SnapshotDate() As %String
{
    quit ..#SNAPSHOTDATE
}

ClassMethod SnapshotHorolog() As %Date
{
    quit $ZDATEH(..SnapshotDate(), 3)
}

ClassMethod LotCutoffDate() As %String
{
    quit $ZDATE(..SnapshotHorolog() + ..#LOTDAYS, 3)
}

ClassMethod LotCutoffHorolog() As %Date
{
    quit ..SnapshotHorolog() + ..#LOTDAYS
}

ClassMethod ExpiryWatchDays() As %Integer
{
    set value = $GET(^ControlTower.Config("expiryWatchDays"), ..#EXPIRYDAYS)
    if '$ISVALIDNUM(value) quit ..#EXPIRYDAYS
    set value = +value
    if value < 0 quit ..#EXPIRYDAYS
    if value > 3650 quit ..#EXPIRYDAYS
    quit value \ 1
}

ClassMethod ExpiryWatchDate() As %String
{
    quit $ZDATE(..SnapshotHorolog() + ..ExpiryWatchDays(), 3)
}

ClassMethod ExpiryWatchHorolog() As %Date
{
    quit ..SnapshotHorolog() + ..ExpiryWatchDays()
}

ClassMethod HumidityThreshold() As %Double
{
    set value = $GET(^ControlTower.Config("humidityThreshold"), ..#HUMIDITYTHRESHOLD)
    if '$ISVALIDNUM(value) quit ..#HUMIDITYTHRESHOLD
    set value = +value
    if value < 0 quit ..#HUMIDITYTHRESHOLD
    if value > 100 quit ..#HUMIDITYTHRESHOLD
    quit value
}

ClassMethod DefaultLocation() As %String
{
    quit ..#DEFAULTLOCATION
}

ClassMethod SCOVersion() As %String
{
    quit ..#SCOVERSION
}

}
