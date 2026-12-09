#!/usr/bin/env bash
# Creates or updates a Stash Profile (custom metadata record) and deploys just that record.
#
# Usage:
#   bash scripts/new-profile.sh <ProfileName> <Objects> [MaxFiles] [MaxSizeMB] [Extensions] [NameTemplate] [Org]
#
# Examples:
#   bash scripts/new-profile.sh Project_Uploads Project__c
#   bash scripts/new-profile.sh Project_Uploads Project__c 50 100 "pdf,png,jpg" "{record.Name}_{index}_{original}"
#   bash scripts/new-profile.sh Case_Uploads Case 10 25 "" "" personal
#
# Pass "" to skip an argument. Objects can be a comma list, e.g. "Project__c,Case".
set -euo pipefail

NAME="${1:?Profile name required, e.g. Project_Uploads}"
OBJECTS="${2:-}"
MAXFILES="${3:-20}"
SIZE="${4:-100}"
EXT="${5:-}"
TEMPLATE="${6:-}"
ORG="${7:-personal}"

cd "$(dirname "$0")/.."
FILE="force-app/main/default/customMetadata/Stash_Profile.${NAME}.md-meta.xml"
LABEL="${NAME//_/ }"

field() { # <api name> <value> <xsd type>
  if [ -z "$2" ]; then
    printf '    <values>\n        <field>%s</field>\n        <value xsi:nil="true"/>\n    </values>\n' "$1"
  else
    printf '    <values>\n        <field>%s</field>\n        <value xsi:type="xsd:%s">%s</value>\n    </values>\n' "$1" "$3" "$2"
  fi
}

{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<CustomMetadata xmlns="http://soap.sforce.com/2006/04/metadata" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">'
  echo "    <label>${LABEL}</label>"
  echo '    <protected>false</protected>'
  field Allowed_Extensions__c "$EXT" string
  field Allowed_Objects__c "$OBJECTS" string
  field Max_File_Size_MB__c "$SIZE" double
  field Max_Files__c "$MAXFILES" double
  field Name_Template__c "$TEMPLATE" string
  field Session_Minutes__c "120" double
  echo '</CustomMetadata>'
} > "$FILE"

echo "Wrote $FILE"
sf project deploy start --metadata "CustomMetadata:Stash_Profile.${NAME}" --target-org "$ORG"
