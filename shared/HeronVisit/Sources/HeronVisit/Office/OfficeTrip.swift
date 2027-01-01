import HeronAvatar

/// The Mobile Office is the team's own office in another style.
@MainActor
public extension OfficePlanner {
    /// The office as its owner arranged it, in the style chosen for a trip. Furniture the owner placed stays where it is;
    /// furniture that came with the old style gives way to what the new one brings.
    func office(_ plan: OfficePlan, in style: String) -> OfficePlan {
        guard plan.style != style else { return plan }
        // Asked each time a page is drawn, and the answer needs the script.
        if let last = OfficeTrip.last, last.plan == plan, last.style == style { return last.made }
        let made = self.style(plan, style, furniture: !isArranged(plan))
        OfficeTrip.last = (plan, style, made)
        return made
    }
}

@MainActor
private enum OfficeTrip {
    static var last: (plan: OfficePlan, style: String, made: OfficePlan)?
}
