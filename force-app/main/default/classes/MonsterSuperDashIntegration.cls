@RestResource(urlMapping = '/MonsterSuperDashIntegration/')
global class MonsterSuperDashIntegration{
    
    global static Boolean runTrigger = true;
    global static Map<Id,User> userMap = new Map<Id,User>();
    global static Map<Id,User> userMapToBeUpdated = new Map<Id,User>();
    
    @HttpPost
    global static String doPost(){
        // Logging is configured in Setup > Custom Metadata Types > Integration Log Setting > MonsterSuperDashIntegration
        IntegrationLogger logger = new IntegrationLogger('MonsterSuperDashIntegration');
        logger.logRequest(RestContext.request);
        try {
            String result = processRequest(logger);
            logger.finish(result);
            return result;
        } catch (Exception e) {
            logger.fail(e);
            throw e;
        }
    }
    
    private static String processRequest(IntegrationLogger logger){
        
        RestRequest req = RestContext.request;
        String jsonBody = req.requestBody.toString();
        
        // Deserialize new request body 
        CleverTapRequest requestBody = (CleverTapRequest) JSON.deserialize(UtmAttributionService.sanitizePayload(jsonBody), CleverTapRequest.class); 
        if (requestBody == null || requestBody.profiles == null || requestBody.profiles.isEmpty()) { return 'No profiles found'; } 
        List<MonsterWrapper> bodyList = requestBody.profiles;
        logger.setRecordsReceived(bodyList.size());
        
        Set<String> emailSet = new Set<String>();
        Set<String> phoneSet = new Set<String>();
        Set<String> stateSet = new Set<String>();
        
        for (MonsterWrapper w : bodyList){
            if (String.isNotBlank(w.Email))
                emailSet.add(w.Email);
            
            phoneSet.addAll(leadPhones(w));
            
            if (String.isNotBlank(w.state))
                stateSet.add(w.state.toLowerCase());
        }
        
        // Deduplication: by phone (as sent, not normalized) against Phone; email is the fallback
        // when a profile has no phone.
        // If several accounts share a phone or email, the oldest one wins.
        Map<String, Account> existingByPhone = new Map<String, Account>();
        Map<String, Account> existingByEmail = new Map<String, Account>();
        // Separate queries on purpose: Email__c is indexed, Phone is not, and OR-ing them forces a full table scan.
        if (!phoneSet.isEmpty()){
            for (Account acc : [
                SELECT Id, Phone, Email__c, CreatedDate, Last_Activity_Created_Date__c,
                Lead_Source1__c, Clevertap_Date__c, Integration_Sources__c,
                UTM_Source__c, UTM_Medium__c, UTM_Campaign__c, UTM_Content__c, UTM_Term__c
                FROM Account
                WHERE Phone IN :phoneSet
                ORDER BY CreatedDate ASC
            ]){
                if (!existingByPhone.containsKey(acc.Phone))
                    existingByPhone.put(acc.Phone, acc);
            }
        }
        if (!emailSet.isEmpty()){
            for (Account acc : [
                SELECT Id, Phone, Email__c, CreatedDate, Last_Activity_Created_Date__c,
                Lead_Source1__c, Clevertap_Date__c, Integration_Sources__c,
                UTM_Source__c, UTM_Medium__c, UTM_Campaign__c, UTM_Content__c, UTM_Term__c
                FROM Account
                WHERE Email__c IN :emailSet
                ORDER BY CreatedDate ASC
            ]){
                if (!existingByEmail.containsKey(acc.Email__c))
                    existingByEmail.put(acc.Email__c, acc);
            }
        }
        
        RecordType rt = [
            SELECT Id FROM RecordType
            WHERE DeveloperName = 'Person_Account'
            LIMIT 1
        ];
        
        // 🔒 Lock members
        List<Lead_Assignment_Members__c> members = [
            SELECT Id, Name, State_Selection__c,
            Years_Of_Experience__c,
            User__c
            FROM Lead_Assignment_Members__c
            WHERE State_Selection__c != null
            AND User__r.isActive = true
        ];
        
        // 🔒 Lock logs
        List<Lead_Assignment_State_Log__c> stateLogs = [
            SELECT Id, Assignment_Key__c,
            Lead_Assignment_Member__c,
            State__c,
            Last_Assigned_Time__c
            FROM Lead_Assignment_State_Log__c
            WHERE State__c IN :stateSet
        ];
        
        userMap = new Map<Id,User>([SELECT Id,Account_Count__c FROM User WHERE isActive = true]);
        logger.debug('Existing accounts matched: ' + (existingByPhone.size() + existingByEmail.size()) + ', assignment members: ' + members.size()
                     + ', state logs: ' + stateLogs.size() + ', active users: ' + userMap.size());
        
        Map<String, Map<Id, Lead_Assignment_State_Log__c>> stateLogMap =
            new Map<String, Map<Id, Lead_Assignment_State_Log__c>>();
        
        for (Lead_Assignment_State_Log__c log : stateLogs){
            String s = log.State__c.toLowerCase();
            
            if (!stateLogMap.containsKey(s))
                stateLogMap.put(s, new Map<Id, Lead_Assignment_State_Log__c>());
            
            stateLogMap.get(s).put(log.Lead_Assignment_Member__c, log);
        }
        
        Map<String, Lead_Assignment_State_Log__c> logsToUpsertMap =
            new Map<String, Lead_Assignment_State_Log__c>();
        
        Map<String,Account> accountsToInsert = new Map<String,Account>();
        Map<String,Account> accountsToUpdate = new Map<String,Account>();
        Set<String> processedEmails = new Set<String>();
        Map<String, UtmAttributionService.Snapshot> utmSnapshots = new Map<String, UtmAttributionService.Snapshot>();
        Map<Id, UtmAttributionService.Snapshot> utmHistoryToWrite = new Map<Id, UtmAttributionService.Snapshot>();
        
        Map<Id, Lead_Assignment_Members__c> mapOfleadAssignmentMembers = new  Map<Id, Lead_Assignment_Members__c>();
        
        for (MonsterWrapper w : bodyList){
            List<String> phones = leadPhones(w);
            String dedupKey = phones.isEmpty() ? w.Email : phones[0];
            if (String.isBlank(dedupKey)){
                logger.recordResult(w.seekerid, IntegrationLogger.ACTION_INSERT, false, 'Skipped: profile has neither phone nor email');
                continue;
            }
            
            Account acc = new Account();
            acc.Seeker_ID__c = w.seekerid;
            acc.First_Name__c = firstNonBlank(w.firstName, w.fname);
            acc.Last_Name__c = w.lname;
            acc.Email__c = w.Email;
            acc.city__c = w.city;
            acc.Institute_Name__c = w.instituteName;
            acc.Program_Name__c = w.programName;
            acc.Alternate_Email__c = w.alt_email;
            acc.Phone = firstNonBlank(w.phone, w.primary_phone);
            acc.Mobile__c = w.mobile;
            acc.Location__c = w.CurrentLocation;
            acc.Experience__c = w.Experience;
            acc.Categories__c = w.Categories;
            acc.Resume__c = w.Resume;
            acc.APAC_Industry__c = w.Industry;
            acc.Role__c = w.Roles;
            acc.ResumeID__c = w.ResId;
            acc.Salary__c = w.Salary;
            acc.Registration_Date__c = w.Registration;
            acc.Update_Date__c = w.Updatedate;
            acc.Nationality__c = w.Nationality;
            acc.PA_Address__c = w.Address;
            acc.PA_Country__c = w.Country;
            acc.Source_File__c = w.Source_File;
            acc.Name = (String.isBlank(firstNonBlank(w.firstName, w.fname)) ? '' : firstNonBlank(w.firstName, w.fname))
                + (String.isBlank(w.lname) ? '' : ' ' + w.lname);
            acc.Integration__c = true;
            acc.Person_Account__c = true;
            acc.RecordTypeId = rt.Id;
            acc.Lead_Source1__c = 'SuperDash';
            acc.Lead_Score__c = w.leadscore;
            acc.Team__c = firstNonBlank(w.channel, w.team);
            acc.Last_Owner_Update__c = System.today();
            acc.Highest_Education__c = w.highest_education;
            acc.Passing_Year__c = w.passing_year;
            acc.Company_Name__c = w.company_name;
            acc.Page_URL__c = w.pageUrl;
            acc.Page_Name__c = w.pageName;
            acc.State_N__c = w.state;
            
            if(w.pageview != null){
                if(w.pageview.length() <= 255){
                    acc.Page_View__c = w.pageview;
                }
            }
            
            acc.cart__c = w.cart;
            acc.Salary_Range__c = w.salary_range;
            acc.Lead_Source__c = 'SuperDash';
                acc.UTM_Campaign__c  = 'SUPERDASH';
            acc.UTM_Content__c  = w.utmContent;
            // camelCase keys (utmSource etc.) take priority; snake_case kept for backward compatibility
            acc.UTM_Source__c  = String.isNotBlank(w.utmSource) ? w.utmSource : w.utm_source;
            acc.UTM_Medium__c = String.isNotBlank(w.utmMedium) ? w.utmMedium : w.utm_medium;
            acc.UTM_Term__c  = String.isNotBlank(w.utmTerm) ? w.utmTerm : w.utm_term;
            acc.Lead_Type__c = w.leadType;
            
            if(w.preferredSlot != null){
                acc.Preferred_Slot_Type__c = w.preferredSlot.type;
                acc.Preferred_Slot_Start__c = UtmAttributionService.epochMsToDatetime(w.preferredSlot.startTime);
                acc.Preferred_Slot_End__c = UtmAttributionService.epochMsToDatetime(w.preferredSlot.endTime);
            }
            acc.Preferred_specialisation__c  = w.pref_specialization;
            acc.Work_Experience__c = w.exp_range;
            acc.Call_Recording_URL__c = w.callRecordingUrl;
            acc.LeadScore_Reasoning__c  = firstNonBlank(w.declinereason, w.leadScoreReasoning);
            acc.Over_All_Call_Summary__c  = firstNonBlank(w.summary, w.overAllCallSummary);
            
            system.debug(w.pageVisitedUrl);
            
            if(!String.isBlank(w.pageVisitedUrl) && w.pageVisitedUrl != null){
                acc.Page_Visited_Url__c = w.pageVisitedUrl;
            }
            
            Lead_Assignment_Members__c assignedMember =
                assignLead(w.state, members, stateLogMap, logsToUpsertMap);
            
            Boolean allowReassign = true;
            
            Account oldAcc;
            for (String p : phones){
                if (existingByPhone.containsKey(p)){
                    oldAcc = existingByPhone.get(p);
                    break;
                }
            }
            if (oldAcc == null && String.isNotBlank(w.Email))
                oldAcc = existingByEmail.get(w.Email);
            
            if (oldAcc != null){
                acc.Id = oldAcc.Id;
                
                Date createdPlus7 = oldAcc.CreatedDate.date().addDays(7);
                
                // Case 1: Activity exists
                if (oldAcc.Last_Activity_Created_Date__c != null){
                    
                    if (oldAcc.Last_Activity_Created_Date__c <= createdPlus7){
                        allowReassign = false;
                    }
                    
                }
                // Case 2: No activity → check CreatedDate + 7
                else {
                    
                    if (Date.today() <= createdPlus7){
                        allowReassign = false;
                    }
                    
                }
            }
            
            
            utmSnapshots.put(dedupKey, UtmAttributionService.prepare(acc, oldAcc, 'SUPERDASH'));
            
            logger.debug('seekerid=' + w.seekerid + ', state=' + w.state + ', existing=' + (acc.Id != null)
                         + ', assignedMember=' + (assignedMember == null ? null : assignedMember.Id) + ', allowReassign=' + allowReassign);
            
            runTrigger = false;
            
            if (assignedMember != null && allowReassign){
                mapOfleadAssignmentMembers.put(assignedMember.Id, assignedMember);
                acc.Lead_Assignment_Member__c = assignedMember.Id;
                acc.OwnerId = assignedMember.User__c;
                acc.AssignmentReason__c = 'STATE_USER';
                
                userMap.put(assignedMember.User__c,updateUserCount(userMap,assignedMember.User__c));
            }
            
            if (oldAcc != null){
                // Update only what the payload actually carries, so a sparse payload doesn't null out existing data
                Account slim = new Account(Id = acc.Id);
                for (String fieldName : acc.getPopulatedFieldsAsMap().keySet()){
                    Object fieldValue = acc.get(fieldName);
                    if (fieldValue != null && fieldName != 'Id')
                        slim.put(fieldName, fieldValue);
                }
                acc = slim;
                
                if (accountsToUpdate.containsKey(dedupKey)){
                    preserveNonBlankFields(acc, accountsToUpdate.get(dedupKey));
                }
                accountsToUpdate.put(dedupKey,acc);
            } else {
                if (accountsToInsert.containsKey(dedupKey)){
                    preserveNonBlankFields(acc, accountsToInsert.get(dedupKey));
                }
                accountsToInsert.put(dedupKey,acc);
            }
        }
        
        logger.debug('Accounts to insert: ' + accountsToInsert.size() + ', to update: ' + accountsToUpdate.size()
                     + ', assignment state logs to upsert: ' + logsToUpsertMap.size());
        
        List<ResponseWrapper> responseList = new List<ResponseWrapper>();
        
        if ( !accountsToInsert.values().isEmpty() ){
            List<String> insertKeys = new List<String>(accountsToInsert.keySet());
            List<Account> insertList = new List<Account>();
            for (String k : insertKeys) insertList.add(accountsToInsert.get(k));
            Database.SaveResult[] insertResults = Database.insert (insertList, false);
            
            for ( Integer i = 0; i < insertResults.size(); i++ ){
                Account acc = insertList[i];
                logger.recordResult(String.isNotBlank(acc.Phone) ? acc.Phone : acc.Email__c, IntegrationLogger.ACTION_INSERT, insertResults[i]);
                if ( insertResults[i].isSuccess() ){
                    utmHistoryToWrite.put(acc.Id, utmSnapshots.get(insertKeys[i]));
                    responseList.add(new ResponseWrapper(acc.Email__c, 'Lead inserted successfully and assigned', mapOfleadAssignmentMembers.get(acc.Lead_Assignment_Member__c)));
                } else{
                    system.debug(insertResults[i].getErrors()[0].getMessage());
                    responseList.add(new ResponseWrapper(acc.Email__c, 'Lead failed: ' + insertResults[i].getErrors()[0].getMessage()));
                }
            }
        }
        
        if ( !accountsToUpdate.values().isEmpty() ){
            List<String> updateKeys = new List<String>(accountsToUpdate.keySet());
            List<Account> updateList = new List<Account>();
            for (String k : updateKeys) updateList.add(accountsToUpdate.get(k));
            Database.SaveResult[] updateResults = Database.update (updateList, false);
            
            for ( Integer i = 0; i < updateResults.size(); i++ ){
                Account acc = updateList[i];
                logger.recordResult(String.isNotBlank(acc.Phone) ? acc.Phone : acc.Email__c, IntegrationLogger.ACTION_UPDATE, updateResults[i]);
                if ( updateResults[i].isSuccess() ){
                    utmHistoryToWrite.put(acc.Id, utmSnapshots.get(updateKeys[i]));
                    responseList.add(new ResponseWrapper(acc.Email__c, 'Lead updated successfully and is currently assigned', mapOfleadAssignmentMembers.get(acc.Lead_Assignment_Member__c)));
                } else{
                    system.debug(updateResults[i].getErrors()[0].getMessage());
                    responseList.add(new ResponseWrapper(acc.Email__c, 'Lead update failed: ' + updateResults[i].getErrors()[0].getMessage()));
                }
            }
        }
        
        UtmAttributionService.recordHistory(utmHistoryToWrite);
        
        updateUsers();
        
        if (!logsToUpsertMap.isEmpty())
            upsert logsToUpsertMap.values() Assignment_Key__c;
        
        return 'Success';
    }
    
    // Phone numbers a profile carries for the lead, in priority order (assistantPhone is the dialer's, so excluded).
    private static List<String> leadPhones(MonsterWrapper w){
        List<String> phones = new List<String>();
        for (String p : new List<String>{ w.phone, w.primary_phone }){
            if (String.isNotBlank(p) && !phones.contains(p))
                phones.add(p);
        }
        return phones;
    }
    
    private static String firstNonBlank(String preferred, String fallback){
        return String.isNotBlank(preferred) ? preferred : fallback;
    }
    
    @future
    public static void updateUsers(){
        Database.update(userMap.values(),false);
        
    }
    
    
    public static User updateUserCount(Map<Id, User> userRecordMap, String userId) {
        User userRecord = new User();
        
        if (userRecordMap.containsKey(userId)) {
            userRecord = userRecordMap.get(userId);
            
            userRecord.Account_Count__c = (userRecord.Account_Count__c == null) ? 1 : userRecord.Account_Count__c + 1;
        }
        
        return userRecord;
    }
    
    public static Lead_Assignment_Members__c assignLead(
        String state,
        List<Lead_Assignment_Members__c> members,
        Map<String, Map<Id, Lead_Assignment_State_Log__c>> stateLogMap,
        Map<String, Lead_Assignment_State_Log__c> logsToUpsertMap){
            
            if (String.isBlank(state))
                return null;
            
            state = state.toLowerCase();
            
            List<Lead_Assignment_Members__c> eligible =
                new List<Lead_Assignment_Members__c>();
            
            for (Lead_Assignment_Members__c m : members){
                if (m.State_Selection__c != null &&
                    m.State_Selection__c.toLowerCase().contains(state))
                    eligible.add(m);
            }
            
            if (eligible.isEmpty())
                return null;
            
            eligible.sort(new ExperienceComparator());
            
            if (!stateLogMap.containsKey(state))
                stateLogMap.put(state, new Map<Id, Lead_Assignment_State_Log__c>());
            
            Map<Id, Lead_Assignment_State_Log__c> memberLogs =
                stateLogMap.get(state);
            
            Integer assignedCount = 0;
            
            for (Lead_Assignment_Members__c m : eligible){
                if (memberLogs.containsKey(m.Id) &&
                    memberLogs.get(m.Id).Last_Assigned_Time__c != null)
                    assignedCount++;
            }
            
            if (assignedCount == eligible.size()){
                for (Lead_Assignment_State_Log__c log : memberLogs.values()){
                    log.Last_Assigned_Time__c = null;
                    logsToUpsertMap.put(log.Assignment_Key__c, log);
                }
            }
            
            for (Lead_Assignment_Members__c m : eligible){
                
                if (!memberLogs.containsKey(m.Id) ||
                    memberLogs.get(m.Id).Last_Assigned_Time__c == null){
                        
                        String key = m.Id + '-' + state;
                        
                        Lead_Assignment_State_Log__c log =
                            memberLogs.containsKey(m.Id)
                            ? memberLogs.get(m.Id)
                            : new Lead_Assignment_State_Log__c(
                                Assignment_Key__c = key,
                                Lead_Assignment_Member__c = m.Id,
                                State__c = state
                            );
                        
                        log.Last_Assigned_Time__c = System.now();
                        
                        logsToUpsertMap.put(key, log);
                        memberLogs.put(m.Id, log);
                        
                        return m;
                    }
            }
            
            return null;
        }
    
    public class ExperienceComparator
        implements Comparator<Lead_Assignment_Members__c>{
            
            public Integer compare(
                Lead_Assignment_Members__c a,
                Lead_Assignment_Members__c b){
                    
                    Decimal expA = a.Years_Of_Experience__c == null ? 0 : a.Years_Of_Experience__c;
                    Decimal expB = b.Years_Of_Experience__c == null ? 0 : b.Years_Of_Experience__c;
                    
                    if (expA == expB) return 0;
                    
                    return expA > expB ? -1 : 1;
                }
        }
    
    global class CleverTapRequest { 
        public Boolean is_test; 
        public Integer targetId;  
        public List<MonsterWrapper> profiles; 
    }
    
    global class MonsterWrapper{
        public String seekerid;
        public String fname;
        public String lname;
        public String Email;
        public String alt_email;
        public String primary_phone;
        public String mobile;
        public String CurrentLocation;
        public String Experience;
        public String Categories;
        public String Resume;
        public String Industry;
        public String Roles;
        public String ResId;
        public String Salary;
        public Datetime Registration;
        public Datetime Updatedate;
        public String Nationality;
        public String Address;
        public String Country;
        public String Source_File;
        public String attchname;
        public String leadsource;
        public String leadscore;
        public String team;
        public String highest_education;
        public String passing_year;
        public String company_name;
        public String pageName;
        public String pageUrl;
        public String programName;
        public String instituteName;
        public String city;
        public String state;
        public String pageview;
        public String cart;
        public String cart_product;
        public String salary_range;
        public String utm_campaign;
        public String utm_source; 
        public String utm_medium;
        public String utm_term;
        public String utmSource;
        public String utmMedium;
        public String utmTerm;
        public String utmContent;
        public String leadType;
        public PreferredSlotWrapper preferredSlot;
        public String pageVisitedUrl;
        public String exp_range;
        public String pref_specialization;
        public String callRecordingUrl;
        public String leadScoreReasoning;
        public String overAllCallSummary;
        // Keys sent by the dialer payload
        public String firstName;
        public String phone;
        public String channel;
        public String declinereason;
        public String summary;
        // Received but not yet mapped to an Account field
        public String callId;
        public String assistantId;
        public String assistantPhone;
        public String callbackTime;
        public String conversationCompleted;
        public String languageBarrier;
        public String conversation;
        public String callDirection;
        public String callEndReason;
        public String callDuration;
        public String callStartTime;
        public String callEndTime;
    }
    
    
    global class PreferredSlotWrapper{
        public String type;
        public String startTime; // epoch milliseconds
        public String endTime;   // epoch milliseconds
    }
    
    global class ResponseWrapper{
        public String emailId;
        public String message;
        public Lead_Assignment_Members__c assigneeDetails;
        public ResponseWrapper(String emailId, String message, Lead_Assignment_Members__c assigneeDetails){
            this.emailId = emailId;
            this.message = message;
            this.assigneeDetails = assigneeDetails;
        }
        
        public ResponseWrapper(String emailId, String message){
            this.emailId = emailId;
            this.message = message;
            this.assigneeDetails = null;
        }
        
    }
    
    private static final List<String> FIELDS_TO_PRESERVE = new List<String>{
        'Page_Visited_Url__c',
            'UTM_Campaign__c',
            'UTM_Content__c',
            'UTM_Source__c',
            'UTM_Medium__c',
            'UTM_Term__c',
            'Foundit_Potential__c',
            'Work_Experience__c'
            };
                
                private static void preserveNonBlankFields(Account newAcc, Account prevAcc){
                    for (String fieldName : FIELDS_TO_PRESERVE){
                        String newVal = (String) newAcc.get(fieldName);
                        if (String.isBlank(newVal)){
                            String prevVal = (String) prevAcc.get(fieldName);
                            if (!String.isBlank(prevVal)){
                                newAcc.put(fieldName, prevVal);
                            }
                        }
                    }
                }
}