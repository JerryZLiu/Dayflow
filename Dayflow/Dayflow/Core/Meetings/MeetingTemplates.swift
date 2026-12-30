//
//  MeetingTemplates.swift
//  Dayflow
//
//  Summary templates ported from Anarlog
//  (crates/db-app/migrations/20260524000000_default_templates.sql).
//  Copyright (c) 2023-present Fastrepl, Inc. Licensed under the MIT License;
//  see THIRD_PARTY_NOTICES.md.
//

struct MeetingTemplateSection: Equatable, Sendable {
  let title: String
  let description: String?
}

struct MeetingTemplate: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let description: String?
  let category: String
  let sections: [MeetingTemplateSection]
}

enum MeetingTemplates {
  static func template(id: String?) -> MeetingTemplate? {
    guard let id else { return nil }
    return all.first { $0.id == id }
  }

  static let all: [MeetingTemplate] = [
    MeetingTemplate(
      id: "default-one-on-one-meeting", title: "1:1 Meeting",
      description: "For structured one-on-one meetings with team members", category: "Management",
      sections: [
        MeetingTemplateSection(title: "Updates", description: "What's been happening since last time?"),
        MeetingTemplateSection(title: "Wins & Challenges", description: "Celebrate successes and discuss obstacles"),
        MeetingTemplateSection(title: "Goals & Progress", description: "Review current goals and track progress"),
        MeetingTemplateSection(title: "Feedback", description: "Two-way feedback exchange"),
        MeetingTemplateSection(title: "Action Items", description: "Next steps and commitments"),
      ]),
    MeetingTemplate(
      id: "default-board-meeting", title: "Board Meeting",
      description: "For board meetings and governance discussions", category: "Leadership",
      sections: [
        MeetingTemplateSection(title: "Company Performance", description: "Financial and operational updates"),
        MeetingTemplateSection(title: "Strategic Initiatives", description: "Progress on key strategic priorities"),
        MeetingTemplateSection(title: "Financial Review", description: "Budget, runway, and financial health"),
        MeetingTemplateSection(title: "Board Decisions", description: "Resolutions and governance matters"),
        MeetingTemplateSection(title: "Risk & Compliance", description: "Risk management and compliance updates"),
        MeetingTemplateSection(title: "Next Steps", description: "Action items and follow-ups"),
      ]),
    MeetingTemplate(
      id: "default-brainstorming-session", title: "Brainstorming Session",
      description: "For creative brainstorming and ideation sessions", category: "Product",
      sections: [
        MeetingTemplateSection(title: "Session Goal", description: "What problem or opportunity are we exploring?"),
        MeetingTemplateSection(title: "Ideas Generated", description: "All ideas captured during brainstorming"),
        MeetingTemplateSection(title: "Promising Concepts", description: "Ideas worth exploring further"),
        MeetingTemplateSection(title: "Evaluation Criteria", description: "How we'll assess ideas"),
        MeetingTemplateSection(title: "Next Steps", description: "Action items to move forward"),
      ]),
    MeetingTemplate(
      id: "default-client-kickoff", title: "Client Kickoff Meeting",
      description: "For starting new client engagements and setting expectations", category: "Customer Success",
      sections: [
        MeetingTemplateSection(title: "Project Overview", description: "Scope, objectives, and deliverables"),
        MeetingTemplateSection(title: "Team Introductions", description: "Roles and responsibilities"),
        MeetingTemplateSection(title: "Timeline & Milestones", description: "Project schedule and key dates"),
        MeetingTemplateSection(title: "Communication Plan", description: "Meeting cadence and updates"),
        MeetingTemplateSection(title: "Success Criteria", description: "How we measure project success"),
        MeetingTemplateSection(title: "Next Steps", description: "Immediate action items"),
      ]),
    MeetingTemplate(
      id: "default-customer-discovery", title: "Customer Discovery Interview",
      description: "For conducting customer discovery and user research interviews", category: "Product",
      sections: [
        MeetingTemplateSection(title: "Background", description: "Customer context and background"),
        MeetingTemplateSection(title: "Current Process", description: "How they currently solve the problem"),
        MeetingTemplateSection(title: "Pain Points", description: "Challenges and frustrations"),
        MeetingTemplateSection(title: "Needs & Goals", description: "What they're trying to achieve"),
        MeetingTemplateSection(title: "Feedback on Solution", description: "Reactions to proposed solution"),
        MeetingTemplateSection(title: "Key Insights", description: "Main takeaways and learnings"),
      ]),
    MeetingTemplate(
      id: "default-daily-standup", title: "Daily Standup",
      description: "For quick daily syncs to share progress and blockers", category: "Engineering",
      sections: [
        MeetingTemplateSection(title: "Yesterday's Accomplishments", description: "What did you complete yesterday?"),
        MeetingTemplateSection(title: "Today's Plan", description: "What are you working on today?"),
        MeetingTemplateSection(title: "Blockers", description: "Any obstacles or help needed?"),
        MeetingTemplateSection(title: "Team Updates", description: "Important announcements or information"),
      ]),
    MeetingTemplate(
      id: "default-executive-briefing", title: "Executive Briefing",
      description: "For capturing high-level strategic discussions and decisions", category: "Leadership",
      sections: [
        MeetingTemplateSection(title: "Strategic Overview", description: "High-level context and objectives"),
        MeetingTemplateSection(title: "Key Metrics", description: "Performance indicators and trends"),
        MeetingTemplateSection(title: "Major Decisions", description: "Strategic decisions and rationale"),
        MeetingTemplateSection(title: "Resource Allocation", description: "Budget and resource commitments"),
        MeetingTemplateSection(title: "Risks & Opportunities", description: "Strategic risks and growth opportunities"),
        MeetingTemplateSection(title: "Action Items", description: "Executive-level follow-ups"),
      ]),
    MeetingTemplate(
      id: "default-incident-postmortem", title: "Incident Postmortem",
      description: "For conducting blameless postmortems after incidents or outages", category: "Engineering",
      sections: [
        MeetingTemplateSection(title: "Incident Summary", description: "What happened and when"),
        MeetingTemplateSection(title: "Timeline of Events", description: "Chronological sequence of events"),
        MeetingTemplateSection(title: "Root Cause Analysis", description: "What caused the incident"),
        MeetingTemplateSection(title: "Impact Assessment", description: "Effect on users and business"),
        MeetingTemplateSection(title: "Response & Resolution", description: "How the incident was resolved"),
        MeetingTemplateSection(title: "Lessons Learned", description: "Key takeaways and insights"),
        MeetingTemplateSection(title: "Action Items", description: "Preventive measures and improvements"),
      ]),
    MeetingTemplate(
      id: "default-investor-pitch", title: "Investor Pitch Meeting",
      description: "For pitching to investors and VCs", category: "Fundraising",
      sections: [
        MeetingTemplateSection(title: "Meeting Context", description: "Investor background and meeting purpose"),
        MeetingTemplateSection(title: "Pitch Summary", description: "Key points presented"),
        MeetingTemplateSection(title: "Questions Asked", description: "Investor questions and concerns"),
        MeetingTemplateSection(title: "Feedback Received", description: "Investor reactions and feedback"),
        MeetingTemplateSection(title: "Investment Interest", description: "Level of interest and next steps"),
        MeetingTemplateSection(title: "Follow-up Items", description: "Information requested and action items"),
      ]),
    MeetingTemplate(
      id: "default-lecture-notes", title: "Lecture Notes",
      description: "For capturing and organizing lecture content", category: "Education",
      sections: [
        MeetingTemplateSection(title: "Lecture Information", description: "Course, date, and topic"),
        MeetingTemplateSection(title: "Key Concepts", description: "Main ideas and theories covered"),
        MeetingTemplateSection(title: "Important Definitions", description: "Terms and definitions to remember"),
        MeetingTemplateSection(title: "Examples & Applications", description: "Examples and real-world applications"),
        MeetingTemplateSection(title: "Questions & Clarifications", description: "Items to follow up on"),
        MeetingTemplateSection(title: "Action Items", description: "Homework and next steps"),
      ]),
    MeetingTemplate(
      id: "default-performance-review", title: "Performance Review",
      description: "For conducting employee performance reviews and career development discussions", category: "Management",
      sections: [
        MeetingTemplateSection(title: "Review Period Summary", description: "Overview of the review period"),
        MeetingTemplateSection(title: "Key Accomplishments", description: "Major achievements and contributions"),
        MeetingTemplateSection(title: "Areas of Strength", description: "Skills and behaviors to continue"),
        MeetingTemplateSection(title: "Areas for Development", description: "Growth opportunities and improvements"),
        MeetingTemplateSection(title: "Career Goals", description: "Career aspirations and development path"),
        MeetingTemplateSection(title: "Action Plan", description: "Development goals and next steps"),
      ]),
    MeetingTemplate(
      id: "default-product-roadmap-review", title: "Product Roadmap Review",
      description: "For reviewing and aligning on product roadmap priorities", category: "Product",
      sections: [
        MeetingTemplateSection(title: "Current Status", description: "Progress on in-flight initiatives"),
        MeetingTemplateSection(title: "Upcoming Features", description: "Next quarter priorities and timeline"),
        MeetingTemplateSection(title: "Customer Feedback", description: "Key insights from users and customers"),
        MeetingTemplateSection(title: "Success Metrics", description: "KPIs and measurement approach"),
        MeetingTemplateSection(title: "Resource Allocation", description: "Team assignments and capacity"),
        MeetingTemplateSection(title: "Decisions Made", description: "Key decisions and trade-offs"),
      ]),
    MeetingTemplate(
      id: "default-project-kickoff", title: "Project Kickoff",
      description: "For starting new projects with clear objectives and alignment", category: "Product",
      sections: [
        MeetingTemplateSection(title: "Project Overview", description: nil),
        MeetingTemplateSection(title: "Goals & Success Metrics", description: "Define what success looks like"),
        MeetingTemplateSection(title: "Stakeholders & Roles", description: nil),
        MeetingTemplateSection(title: "Timeline & Milestones", description: nil),
        MeetingTemplateSection(title: "Risks & Dependencies", description: nil),
        MeetingTemplateSection(title: "Next Steps", description: nil),
      ]),
    MeetingTemplate(
      id: "default-sales-discovery-call", title: "Sales Discovery Call",
      description: "For qualifying leads and understanding customer needs", category: "Sales",
      sections: [
        MeetingTemplateSection(title: "Company Overview", description: "Background on the prospect"),
        MeetingTemplateSection(title: "Current Situation", description: "How they operate today"),
        MeetingTemplateSection(title: "Challenges & Pain Points", description: "Problems they're trying to solve"),
        MeetingTemplateSection(title: "Goals & Success Criteria", description: "What success looks like"),
        MeetingTemplateSection(title: "Budget & Timeline", description: "Financial and timing constraints"),
        MeetingTemplateSection(title: "Next Steps", description: "Follow-up actions and timeline"),
      ]),
    MeetingTemplate(
      id: "default-sprint-planning", title: "Sprint Planning",
      description: "For planning development sprints and setting team goals", category: "Engineering",
      sections: [
        MeetingTemplateSection(title: "Sprint Goal", description: "What is the main objective for this sprint?"),
        MeetingTemplateSection(title: "Sprint Backlog", description: "Stories and tasks committed for the sprint"),
        MeetingTemplateSection(title: "Capacity & Availability", description: "Team availability and capacity estimates"),
        MeetingTemplateSection(title: "Dependencies & Risks", description: "External dependencies and potential risks"),
        MeetingTemplateSection(title: "Definition of Done", description: "Acceptance criteria and completion standards"),
      ]),
    MeetingTemplate(
      id: "default-sprint-retrospective", title: "Sprint Retrospective",
      description: "For reflecting on sprints to continuously improve team processes and collaboration", category: "Engineering",
      sections: [
        MeetingTemplateSection(title: "What Went Well", description: "Celebrate wins and positive outcomes"),
        MeetingTemplateSection(title: "What Didn't Go Well", description: "Identify challenges and problems"),
        MeetingTemplateSection(title: "What We Learned", description: "Key insights and takeaways"),
        MeetingTemplateSection(title: "Action Items", description: "Concrete steps for improvement"),
      ]),
    MeetingTemplate(
      id: "default-technical-design-review", title: "Technical Design Review",
      description: "For reviewing technical designs and architecture decisions", category: "Engineering",
      sections: [
        MeetingTemplateSection(title: "Problem Statement", description: "What problem are we solving?"),
        MeetingTemplateSection(title: "Proposed Solution", description: "Technical approach and architecture"),
        MeetingTemplateSection(title: "Alternatives Considered", description: "Other options and trade-offs"),
        MeetingTemplateSection(title: "Implementation Plan", description: "Breakdown of work and timeline"),
        MeetingTemplateSection(title: "Testing Strategy", description: "How we'll validate the solution"),
        MeetingTemplateSection(title: "Risks & Mitigation", description: "Potential issues and contingency plans"),
        MeetingTemplateSection(title: "Decisions & Action Items", description: "Outcomes and next steps"),
      ]),
  ]
}
