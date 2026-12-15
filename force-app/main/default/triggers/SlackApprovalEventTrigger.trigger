trigger SlackApprovalEventTrigger on Slack_Approval__e (after insert) {
    SlackApprovalEventHandler.handle(Trigger.new);
}