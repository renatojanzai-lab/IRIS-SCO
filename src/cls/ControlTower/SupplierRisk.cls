Class ControlTower.SupplierRisk
{

/// Four bounded components total 100 points: delivery performance 50,
/// late shipment count 20, overdue order count 20, and average lateness 10.
ClassMethod Score(onTimePercent As %Double, lateShipments As %Integer, overdueOrders As %Integer, averageLateHours As %Double) As %Integer [ Language = python ]
{
    on_time = max(0.0, min(100.0, float(onTimePercent)))
    late_count = max(0, int(lateShipments))
    overdue_count = max(0, int(overdueOrders))
    late_hours = max(0.0, float(averageLateHours))

    delivery_component = (100.0 - on_time) * 0.50
    shipment_component = min(20.0, late_count * 2.0)
    overdue_component = min(20.0, overdue_count * 5.0)
    delay_component = min(10.0, late_hours / 24.0 * 10.0)
    score = delivery_component + shipment_component + overdue_component + delay_component
    return max(0, min(100, int(score + 0.5)))
}

ClassMethod RiskBand(score As %Integer) As %String
{
    if score < 25 quit "Low"
    if score < 50 quit "Moderate"
    if score < 75 quit "High"
    quit "Critical"
}

}
