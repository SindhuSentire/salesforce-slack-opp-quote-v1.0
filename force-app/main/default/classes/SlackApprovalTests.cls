@IsTest
private class SlackApprovalTests {

    private static final String SECRET = 'test_signing_secret';
    private static final String HOOK = 'https://hooks.slack.com/actions/T1/1/abc';
    // Use the real label value when it is set, so the event trigger agrees even if statics are reset.
    private static final String APPROVER = String.isBlank(System.Label.GM_Approver_Slack_Id)
        ? 'UAPPROVER1' : System.Label.GM_Approver_Slack_Id.trim();
    private static final String OTHER_USER = 'UNOTALLOWED';

    private static List<String> hookBodies = new List<String>();
    private static List<String> apiCalls = new List<String>();
    private static List<String> postedTo = new List<String>();

    public class SlackMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            String ep = req.getEndpoint();
            String body = '{"ok":true}';
            if (ep.startsWith('https://hooks.slack.com/')) {
                hookBodies.add(req.getBody());
                body = 'ok';
            } else {
                apiCalls.add(ep);
                if (ep.contains('chat.postMessage')) {
                    Map<String, Object> b = (Map<String, Object>) JSON.deserializeUntyped(req.getBody());
                    postedTo.add((String) b.get('channel'));
                    body = '{"ok":true,"ts":"333.444","channel":"' + b.get('channel') + '"}';
                }
            }
            HttpResponse r = new HttpResponse();
            r.setStatusCode(200);
            r.setHeader('Content-Type', 'application/json');
            r.setBody(body);
            return r;
        }
    }

    @TestSetup
    static void setup() {
        String stage = [SELECT ApiName FROM OpportunityStage WHERE IsActive = true AND IsClosed = false
                        ORDER BY SortOrder LIMIT 1].ApiName;
        Account a = new Account(Name = 'Slack Approval Test');
        insert a;
        Opportunity o = new Opportunity(Name = 'Slack Approval Opp', AccountId = a.Id, StageName = stage,
            CloseDate = Date.today().addDays(30));
        insert o;
        insert new Quote(Name = 'Slack Approval Quote', OpportunityId = o.Id,
            Status = SlackApprovalConfig.REQUEST_STATUS);
    }

    private static void config(Boolean askReason) {
        SlackApprovalConfig.testSecret = SECRET;
        SlackApprovalConfig.approverSlackId = APPROVER;
        SlackApprovalConfig.askRejectReason = askReason;
    }

    private static Quote qt() {
        return [SELECT Id, Status, OpportunityId FROM Quote WHERE Name = 'Slack Approval Quote' LIMIT 1];
    }

    private static Task decisionTask(Id oppId) {
        List<Task> t = [SELECT Subject, Description FROM Task WHERE WhatId = :oppId AND Subject LIKE '% in Slack:%'];
        return t.isEmpty() ? null : t[0];
    }

    private static Boolean anyHookContains(String text) {
        for (String b : hookBodies) {
            if (b.contains(text)) return true;
        }
        return false;
    }

    private static void post(String payloadJson, Boolean validSignature) {
        String body = 'payload=' + EncodingUtil.urlEncode(payloadJson, 'UTF-8');
        String ts = String.valueOf(System.currentTimeMillis() / 1000);
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/slack/interactivity';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        req.addHeader('X-Slack-Request-Timestamp', ts);
        req.addHeader('X-Slack-Signature', validSignature ? SlackSignature.compute(SECRET, ts, body) : 'v0=bad');
        RestContext.request = req;
        RestContext.response = new RestResponse();
        SlackInteractivityRest.handle();
    }

    private static String buttonPayload(String clicker, String value, String actionId) {
        return JSON.serialize(new Map<String, Object>{
            'type' => 'block_actions',
            'trigger_id' => 'TRIGGER1',
            'response_url' => HOOK,
            'user' => new Map<String, Object>{ 'id' => clicker },
            'actions' => new List<Object>{
                new Map<String, Object>{ 'action_id' => actionId, 'value' => value } }
        });
    }

    private static void click(String clicker, String actionId) {
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Test.startTest();
        post(buttonPayload(clicker, qt().Id + '|' + APPROVER, actionId), true);
        Test.getEventBus().deliver();
        Test.stopTest();
    }

    @IsTest static void approverApprovesQuote() {
        config(false);
        click(APPROVER, 'quote_approve');
        Quote q = qt();
        Assert.areEqual('Approved', q.Status);
        Assert.isTrue(decisionTask(q.OpportunityId).Subject.startsWith('Quote approved'));
        Assert.areEqual(200, RestContext.response.statusCode);
        Assert.isTrue(anyHookContains('Received'), 'clicker gets an immediate acknowledgement');
    }

    @IsTest static void rejectWithoutReason() {
        config(false);
        click(APPROVER, 'quote_reject');
        Assert.areEqual('Rejected', qt().Status);
    }

    @IsTest static void rejectWithReasonPopup() {
        config(true);
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Quote q = qt();
        Test.startTest();
        post(buttonPayload(APPROVER, q.Id + '|' + APPROVER, 'quote_reject'), true);   // opens the pop-up only
        String submit = JSON.serialize(new Map<String, Object>{
            'type' => 'view_submission',
            'user' => new Map<String, Object>{ 'id' => APPROVER },
            'view' => new Map<String, Object>{
                'callback_id' => 'quote_reject_reason',
                'private_metadata' => JSON.serialize(new Map<String, Object>{
                    'quoteId' => String.valueOf(q.Id), 'responseUrl' => HOOK }),
                'state' => new Map<String, Object>{
                    'values' => new Map<String, Object>{
                        'reason_block' => new Map<String, Object>{
                            'reason' => new Map<String, Object>{ 'value' => 'Discount too high' } } } } }
        });
        post(submit, true);
        Test.getEventBus().deliver();
        Test.stopTest();
        Assert.isTrue(apiCalls[0].contains('views.open'));
        Assert.areEqual('Rejected', qt().Status);
        Assert.isTrue(decisionTask(q.OpportunityId).Description.contains('Discount too high'));
    }

    @IsTest static void otherSlackUserIsBlocked() {
        config(false);
        click(OTHER_USER, 'quote_approve');
        Quote q = qt();
        Assert.areEqual('In Review', q.Status);
        Assert.isNull(decisionTask(q.OpportunityId));
        Assert.isTrue(anyHookContains('not allowed'));
    }

    @IsTest static void forgedEventIsIgnored() {
        config(false);
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Test.startTest();
        EventBus.publish(new Slack_Approval__e(Quote_Id__c = qt().Id, Action__c = 'Approve',
            Slack_User_Id__c = OTHER_USER, Response_Url__c = HOOK));
        Test.getEventBus().deliver();
        Test.stopTest();
        Assert.areEqual('In Review', qt().Status);
    }

    @IsTest static void unknownQuoteChangesNothing() {
        config(false);
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Test.startTest();
        EventBus.publish(new Slack_Approval__e(Quote_Id__c = 'not-an-id', Action__c = 'Approve',
            Slack_User_Id__c = APPROVER, Response_Url__c = HOOK));
        Test.getEventBus().deliver();
        Test.stopTest();
        Assert.areEqual('In Review', qt().Status);
    }

    @IsTest static void alreadyDecidedIsIdempotent() {
        config(false);
        update new Quote(Id = qt().Id, Status = 'Approved');
        click(APPROVER, 'quote_reject');
        Quote q = qt();
        Assert.areEqual('Approved', q.Status);
        Assert.isNull(decisionTask(q.OpportunityId));
    }

    @IsTest static void invalidSignatureIsRejected() {
        config(false);
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Test.startTest();
        post(buttonPayload(APPROVER, qt().Id + '|' + APPROVER, 'quote_approve'), false);
        Test.getEventBus().deliver();
        Test.stopTest();
        Assert.areEqual(401, RestContext.response.statusCode);
        Assert.areEqual('In Review', qt().Status);
    }

    @IsTest static void badButtonValueIsReported() {
        config(false);
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        Test.startTest();
        post(buttonPayload(APPROVER, 'garbage|' + APPROVER, 'quote_approve'), true);
        Test.stopTest();
        Assert.isTrue(anyHookContains('no valid Quote Id'));
    }

    @IsTest static void healthCheck() {
        config(false);
        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        SlackInteractivityRest.health();
        String body = RestContext.response.responseBody.toString();
        Assert.isTrue(body.contains(UserInfo.getOrganizationId()));
        Assert.isTrue(body.contains('"signingSecretConfigured":true'));
    }

    @IsTest static void configChecks() {
        SlackApprovalConfig.approverSlackId = 'D0CLVJ2Q6MC';
        Assert.isFalse(SlackApprovalConfig.approverIdLooksValid(), 'a D... DM channel id is not a member id');
        SlackApprovalConfig.approverSlackId = 'U0ABCDEF12';
        Assert.isTrue(SlackApprovalConfig.approverIdLooksValid());
        Assert.isTrue(SlackApprovalConfig.isApprover(' U0ABCDEF12 '));
        Assert.isFalse(SlackApprovalConfig.isApprover(null));
        Assert.isFalse(SlackApprovalConfig.isSlackResponseUrl('https://evil.example.com/'));
    }

    @IsTest static void signatureChecks() {
        String oldTs = String.valueOf(System.currentTimeMillis() / 1000 - 1000);
        Assert.isFalse(SlackSignature.isValid(SECRET, oldTs, 'x', SlackSignature.compute(SECRET, oldTs, 'x')));
        Assert.isFalse(SlackSignature.isValid(SECRET, 'abc', 'x', 'v0=abc'));
        Assert.isFalse(SlackSignature.isValid(null, oldTs, 'x', 'v0=abc'));
    }

    @IsTest static void dmGoesToLabelUser() {
        config(false);
        SlackApprovalConfig.approverSlackId = 'UGMAPPROVER';
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        QuoteApprovalSlackAction.Request r = new QuoteApprovalSlackAction.Request();
        r.quoteId = qt().Id;
        Test.startTest();
        List<QuoteApprovalSlackAction.Result> res =
            QuoteApprovalSlackAction.run(new List<QuoteApprovalSlackAction.Request>{ r });
        Test.stopTest();
        Assert.isTrue(res[0].success);
        Assert.areEqual(new List<String>{ 'UGMAPPROVER' }, postedTo);
    }

    @IsTest static void noLabelValueSendsNothing() {
        config(false);
        SlackApprovalConfig.approverSlackId = '';
        Test.setMock(HttpCalloutMock.class, new SlackMock());
        QuoteApprovalSlackAction.Request r = new QuoteApprovalSlackAction.Request();
        r.quoteId = qt().Id;
        Test.startTest();
        QuoteApprovalSlackAction.run(new List<QuoteApprovalSlackAction.Request>{ r });
        Test.stopTest();
        Assert.isTrue(postedTo.isEmpty());
    }
}