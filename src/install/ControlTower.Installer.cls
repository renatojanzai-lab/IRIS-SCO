Include %occStatus

Class ControlTower.Installer
{

Parameter APPPATH = "/controltower/api";

Parameter SOURCEDIR = "/external/controltower-src/cls";

ClassMethod Install(targetNamespace As %String = "SC") As %Status
{
    new $NAMESPACE
    set sc = $$$OK
    try {
        set $NAMESPACE = "%SYS"
        set app = ##class(Security.Applications).%OpenId(..#APPPATH)
        if '$ISOBJECT(app) {
            set app = ##class(Security.Applications).%New()
            set app.Name = ..#APPPATH
        }
        set app.NameSpace = targetNamespace
        set app.Type = 2
        set app.DispatchClass = "ControlTower.API"
        set app.AutheEnabled = 96
        set app.Enabled = 1
        set app.Description = "Control Tower contest REST API"
        set sc = app.%Save()
        if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)

        set $NAMESPACE = targetNamespace
        if ##class(%File).DirectoryExists(..#SOURCEDIR) {
            set sc = $SYSTEM.OBJ.LoadDir(..#SOURCEDIR, "k", , 1)
            if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
        }
        set classes = $LISTBUILD("ControlTower.Parameters", "ControlTower.SupplierRisk", "ControlTower.Rules", "ControlTower.HumidityReading", "ControlTower.Humidity", "ControlTower.API", "ControlTower.Installer")
        for index = 1:1:$LISTLENGTH(classes) {
            set sc = $SYSTEM.OBJ.Compile($LIST(classes, index), "ck")
            if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
        }
        if '$DATA(^ControlTower.Config("humidityThreshold")) set ^ControlTower.Config("humidityThreshold") = 80
        if '$DATA(^ControlTower.Config("expiryWatchDays")) set ^ControlTower.Config("expiryWatchDays") = 45
    } catch ex {
        set sc = ex.AsStatus()
    }
    quit sc
}

ClassMethod Verify() As %DynamicObject
{
    new $NAMESPACE
    set result = {}
    set result.ok = 1
    set result.classes = []
    set result.tables = []
    try {
        set $NAMESPACE = "SC"
        set classes = $LISTBUILD("ControlTower.Parameters", "ControlTower.SupplierRisk", "ControlTower.Rules", "ControlTower.HumidityReading", "ControlTower.Humidity", "ControlTower.API", "ControlTower.Installer")
        for index = 1:1:$LISTLENGTH(classes) {
            set name = $LIST(classes, index)
            set compiled = ##class(%Dictionary.CompiledClass).%ExistsId(name)
            do result.classes.%Push({"name": (name), "compiled": (+compiled)})
            if 'compiled set result.ok = 0
        }
        set tables = $LISTBUILD($LISTBUILD("SC_Data", "ProductInventory"), $LISTBUILD("SC_Data", "PurchaseOrder"), $LISTBUILD("SC_Data", "SupplyShipment"), $LISTBUILD("SC_Data", "SalesOrder"), $LISTBUILD("SC_Data", "SalesOrderLine"), $LISTBUILD("SC_Data", "Supplier"), $LISTBUILD("SC_Data", "Product"), $LISTBUILD("SC_Data", "Issue"), $LISTBUILD("ControlTower", "HumidityReading"))
        for index = 1:1:$LISTLENGTH(tables) {
            set table = $LIST(tables, index)
            set schema = $LIST(table, 1), name = $LIST(table, 2)
            set exists = ..TableExists(schema, name)
            do result.tables.%Push({"schema": (schema), "name": (name), "exists": (+exists)})
            if 'exists set result.ok = 0
        }

        set $NAMESPACE = "%SYS"
        set app = ##class(Security.Applications).%OpenId(..#APPPATH)
        set result.webApp = {"path": (..#APPPATH), "exists": 0}
        if $ISOBJECT(app) {
            set result.webApp.exists = 1
            set result.webApp.namespace = app.NameSpace
            set result.webApp.type = app.Type
            set result.webApp.dispatchClass = app.DispatchClass
            set result.webApp.autheEnabled = app.AutheEnabled
            set result.webApp.enabled = app.Enabled
            if app.NameSpace '= "SC" || app.Type '= 2 || app.DispatchClass '= "ControlTower.API" || app.AutheEnabled '= 96 || 'app.Enabled set result.ok = 0
        } else {
            set result.ok = 0
        }
    } catch ex {
        set result.ok = 0
        set result.error = $SYSTEM.Status.GetErrorText(ex.AsStatus())
    }
    quit result
}

ClassMethod TableExists(schema As %String, table As %String) As %Boolean [ Private ]
{
    set statement = ##class(%SQL.Statement).%New()
    set sc = statement.%Prepare("SELECT TABLE_NAME FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ?")
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    set rows = statement.%Execute(schema, table)
    if rows.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, rows.%Message))
    if rows.%Next() quit 1
    quit 0
}

}
