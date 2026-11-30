final jsonConfig = {
  "householdConsentDeclinedUpdate": {
    "models": {
      "HouseholdModel": {
        "mappings": {
          "additionalFields": {
            "firstName": "caregiverConsent.firstName",
            "caregiverConsent": "caregiverConsent.consentToParticipate",
            "familyName": "__concatName:caregiverConsent.lastName",
          },
        },
      },
      "TaskModel": {
        "mappings": {
          "additionalFields": {
            "firstName": "caregiverConsent.firstName",
            "familyName": "__concatName:caregiverConsent.lastName",
            "householdClientReferenceId": "navigation.HouseholdClientReferenceId",
          },
        },
      },
      "IndividualModel": {
        "mappings": {
          "name": {
            "givenName": "caregiverConsent.firstName",
            "familyName": "caregiverConsent.lastName",
          },
        },
      },
    },
  },
  "householdDetailsEdit": {
    "models": {
      "HouseholdModel": {
        "mappings": {
          "memberCount": "householdDetails.memberCount",
          "additionalFields": {
            "firstName": "householdDetails.nameOfIndividual",
            "memberCount": "householdDetails.memberCount",
            "childrenCount": "householdDetails.childrenCount",
            "familyName": "householdDetails.familyname",
          },
        },
      },
      "IndividualModel": {
        "mappings": {
          "mobileNumber": "householdDetails.phone",
          "gender": "householdDetails.gender",
          "name": {
            "givenName": "householdDetails.nameOfIndividual",
            "familyName": "householdDetails.familyname",
          },
        },
      },
    },
  },
  "beneficiaryRegistration": {
    "fallbackModel": "HouseholdModel",
    // fallback model to map form values which are not mapped to any field
    "models": {
      "HouseholdModel": {
        "mappings": {
          "id": "householdDetails.id",
          "memberCount": "householdDetails.memberCount",
          "latitude": "beneficiaryLocation.latLng[0]",
          "longitude": "beneficiaryLocation.latLng[1]",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId":
                "__ref:HouseholdModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "beneficiaryLocation.latLng[0]",
            "longitude": "beneficiaryLocation.latLng[1]",
            "locationAccuracy": "beneficiaryLocation.latLng[2]",
            "addressLine1": "beneficiaryLocation.addressLine1",
            "addressLine2": "addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "type": "__value:PERMANENT",
            "boundaryType": "address.boundaryType",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
            },
            "boundary": "address.boundary",
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "householdType": "__context:householdType",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "additionalFields": {
            "firstName": "householdDetails.nameOfIndividual",
            "childrenCount": "householdDetails.childrenCount",
            "pregnantWomenCount": "householdDetails.pregnantWomenCount",
            "memberCount": "householdDetails.memberCount",
            "caregiverConsent": "caregiverConsent.consentToParticipate",
            "expectedBednetCodes": "householdDetails.expectedBednetCodes"
          }
        }
      },
      "IndividualModel": {
        "mappings": {
          "id": "householdDetails.id",
          "individualId": "householdDetails.individualId",
          "userId": "householdDetails.userId",
          "userUuinamed": "householdDetails.uuid",
          "dateOfBirth": "beneficiaryDetails.dobPicker",
          "mobileNumber": "householdDetails.phone",
          "altContactNumber": "contactInfo.altContact",
          "email": "contactInfo.email",
          "fatherName": "family.fatherName",
          "husbandName": "family.husbandName",
          "photo": "personalDetails.photo",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "name": {
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            "givenName":
                "__switch:caregiverConsent.consentToParticipate:{FALSE:caregiverConsent.firstName,default:householdDetails.nameOfIndividual}",
            "familyName":
                "__switch:caregiverConsent.consentToParticipate:{FALSE:caregiverConsent.lastName,default:householdDetails.familyname}",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
            "additionalFields": {"lastName": "householdDetails.lastName"}
          },
          "additionalFields": {
            "weight": "beneficiaryDetails.weight",
            "height": "beneficiaryDetails.height",
            "isPregnant": "beneficiaryDetails.isPregnant",
            "lastName": "householdDetails.lastName"
          },
          "bloodGroup": "health.bloodGroup",
          "gender": "householdDetails.gender",
          "address": "list:AddressModel",
          "identifiers": "list:IdentifierModel",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "boundaryCode": "__context:boundary.code",
        },
        "listMappings": {
          "IdentifierModel": {
            // listSource points at extraContext['identifierEntries'], built in
            // transformer_executor.dart from (1) the existing hidden
            // "identifiers" idPopulator field (unchanged Beneficiary ID
            // capture) and (2) the new identificationType/identificationNumber
            // fields, when both are filled in. Each entry is a
            // {identifierType, identifierId} map, so the mappings below read
            // plain keys off that per-item map rather than the old
            // "householdDetails.identifiers[0]/[1]" comma-split of a single
            // combined string.
            "listSource": "__context:identifierEntries",
            "mappings": {
              "id": "id",
              "identifierType": "identifierType",
              "identifierId": "identifierId",
              "boundaryCode": "__context:selectedBoundaryCode",
              "nonRecoverableError": "error.nonRecoverable",
              "individualClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "clientReferenceId": "__generate:uuid",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          },
          "AddressModel": {
            "mappings": {
              "id": "address.id",
              "boundaryCode": "__context:selectedBoundaryCode",
              "relatedClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "doorNo": "address.doorNo",
              "latitude": "beneficiaryLocation.latLng[0]",
              "longitude": "beneficiaryLocation.latLng[1]",
              "locationAccuracy": "beneficiaryLocation.latLng[2]",
              "addressLine1": "beneficiaryLocation.addressLine1",
              "addressLine2": "addressLine2",
              "landmark": "address.landmark",
              "city": "address.city",
              "type": "__value:PERMANENT",
              "pincode": "address.pincode",
              "buildingName": "address.buildingName",
              "street": "address.street",
              "boundaryType": "address.boundaryType",
              "locality": {
                "code": "__context:selectedBoundaryCode",
                "name": "__context:boundary.name",
                "nonRecoverableError": "address.nonRecoverable",
                "tenantId": "__context:tenantId",
                "rowVersion": "meta.rowVersion",
              },
              "boundary": "address.boundary",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      },
      "ProjectBeneficiaryModel": {
        "mappings": {
          "id": "beneficiaryDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "tenantId": "__context:tenantId",
          "beneficiaryId": "beneficiaryDetails.beneficiaryId",
          "tag": "beneficiaryDetails.scanner",
          "beneficiaryClientReferenceId":
              "__switch:__context:beneficiaryType:{INDIVIDUAL:__ref:IndividualModel.clientReferenceId,HOUSEHOLD:__ref:HouseholdModel.clientReferenceId}",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "rowVersion": "meta.rowVersion",
          "dateOfRegistration": "householdDetails.dateOfRegistration",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "HouseholdMemberModel": {
        "mappings": {
          "id": "members.id",
          "householdId": "members.householdId",
          "householdClientReferenceId":
              "__ref:HouseholdModel.clientReferenceId",
          "individualId": "members.individualId",
          "individualClientReferenceId":
              "__ref:IndividualModel.clientReferenceId",
          "isHeadOfHousehold": "householdDetails.isHeadOfFamily",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "name":
                "__concatName:beneficiaryDetails.nameOfIndividual,beneficiaryDetails.familyname",
            "gender": "householdDetails.gender",
            "dateOfBirth": "beneficiaryDetails.dobPicker",
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            "beneficiaryId": "beneficiaryDetails.beneficiaryId"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
    }
  },
  // Bulk-creates one ProjectBeneficiaryModel per individual passed in
  // __context:individuals. Used by the search-page OPEN button when the row
  // has zero projectBeneficiaries: the household + individuals already exist
  // in the local store (downsynced), so we only need to mint the PB join rows
  // to enroll every member in the current project — no form, no second
  // registration. Implicit list-item context resolves the bare
  // "clientReferenceId" mapping against individuals[index].clientReferenceId
  // (see transformer_service.dart:882–916).
  "bulkProjectBeneficiaryFromMembers": {
    "models": {
      "ProjectBeneficiaryModel": {
        "listSource": "__context:individuals",
        "mappings": {
          "projectId": "__context:beneficiaryProjectId",
          "tenantId": "__context:tenantId",
          "beneficiaryClientReferenceId": "clientReferenceId",
          "clientReferenceId": "__generate:uuid",
          "dateOfRegistration": "__value:DATETIME.NOW",
          "rowVersion": "meta.rowVersion",
          "auditDetails": "__generate:audit",
          "clientAuditDetails": "__generate:clientAudit",
        }
      }
    }
  },
  "householdConsentRegistration": {
    "fallbackModel": "HouseholdModel",
    "models": {
      "HouseholdModel": {
        "mappings": {
          "id": "housing.id",
          "memberCount": "householdDetails.memberCount",
          "latitude": "beneficiaryLocation.latLng[0]",
          "longitude": "beneficiaryLocation.latLng[1]",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId":
                "__ref:HouseholdModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "beneficiaryLocation.latLng[0]",
            "longitude": "beneficiaryLocation.latLng[1]",
            "locationAccuracy": "beneficiaryLocation.latLng[2]",
            "addressLine1": "beneficiaryLocation.addressLine1",
            "addressLine2": "addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "type": "__value:PERMANENT",
            "boundaryType": "address.boundaryType",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
            },
            "boundary": "address.boundary",
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "householdType": "__context:householdType",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "additionalFields": {
            "childrenCount": "householdDetails.childrenCount",
            "pregnantWomenCount": "householdDetails.pregnantWomenCount",
            "memberCount": "householdDetails.memberCount",
            "caregiverConsent": "caregiverConsent.consentToParticipate",
            "expectedBednetCodes": "householdDetails.expectedBednetCodes"
          }
        }
      }
    }
  },
  "individualRegistration": {
    "fallbackModel": "IndividualModel",
    // fallback model to map form values which are not mapped to any field
    "models": {
      "IndividualModel": {
        "mappings": {
          "id": "personalDetails.id",
          "individualId": "personalDetails.individualId",
          "userId": "personalDetails.userId",
          "userUuid": "personalDetails.uuid",
          "dateOfBirth": "beneficiaryDetails.dobPicker",
          "mobileNumber": "beneficiaryDetails.phone",
          "altContactNumber": "contactInfo.altContact",
          "email": "contactInfo.email",
          "fatherName": "family.fatherName",
          "husbandName": "family.husbandName",
          "photo": "personalDetails.photo",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "name": {
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            // This config drives the ADD_MEMBER flow, whose only page is
            // `beneficiaryDetails` - and form paths are `<pageName>.<field>`.
            // Pointing givenName at `householdDetails` (a page that flow does
            // not have) resolved to null in both directions: members synced
            // with no given name, their overview card rendered "--" for the
            // first name, and editing one left the name field blank because
            // the reverse mapper wrote the value back under the same
            // non-existent page key. Every sibling field here is already
            // `beneficiaryDetails.*`.
            "givenName": "beneficiaryDetails.nameOfIndividual",
            "familyName": "beneficiaryDetails.familyname",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "additionalFields": {
            "weight": "beneficiaryDetails.weight",
            "height": "beneficiaryDetails.height",
            "isPregnant": "beneficiaryDetails.isPregnant"
          },
          "bloodGroup": "health.bloodGroup",
          "gender": "beneficiaryDetails.gender",
          "address": "list:AddressModel",
          "identifiers": "list:IdentifierModel",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "boundaryCode": "__context:boundary.code",
        },
        "listMappings": {
          "IdentifierModel": {
            // See the matching comment in the beneficiaryRegistration config
            // above: listSource reads extraContext['identifierEntries'],
            // which preserves the existing hidden "identifiers" field's
            // behavior as entry 1 and adds the new
            // identificationType/identificationNumber pair as entry 2.
            "listSource": "__context:identifierEntries",
            "mappings": {
              "id": "id",
              "identifierType": "identifierType",
              "identifierId": "identifierId",
              "boundaryCode": "__context:selectedBoundaryCode",
              "nonRecoverableError": "error.nonRecoverable",
              "individualClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "clientReferenceId": "__generate:uuid",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          },
          "AddressModel": {
            "mappings": {
              "id": "address.id",
              "boundaryCode": "__context:selectedBoundaryCode",
              "relatedClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "doorNo": "address.doorNo",
              "latitude": "beneficiaryLocation.latLng[0]",
              "longitude": "beneficiaryLocation.latLng[1]",
              "locationAccuracy": "beneficiaryLocation.latLng[2]",
              "addressLine1": "beneficiaryLocation.addressLine1",
              "addressLine2": "addressLine2",
              "landmark": "address.landmark",
              "city": "address.city",
              "type": "__value:PERMANENT",
              "pincode": "address.pincode",
              "buildingName": "address.buildingName",
              "street": "address.street",
              "boundaryType": "address.boundaryType",
              "locality": {
                "code": "__context:selectedBoundaryCode",
                "name": "__context:boundary.name",
                "nonRecoverableError": "address.nonRecoverable",
                "tenantId": "__context:tenantId",
                "rowVersion": "meta.rowVersion",
              },
              "boundary": "address.boundary",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      },
      "ProjectBeneficiaryModel": {
        "mappings": {
          "id": "beneficiaryDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "tenantId": "__context:tenantId",
          "beneficiaryId": "beneficiaryDetails.beneficiaryId",
          "tag": "beneficiaryDetails.scanner",
          "beneficiaryClientReferenceId":
              "__switch:__context:beneficiaryType:{INDIVIDUAL:__ref:IndividualModel.clientReferenceId,HOUSEHOLD:__context:HouseholdClientReferenceId}",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "rowVersion": "meta.rowVersion",
          "dateOfRegistration": "__value:DATETIME.NOW",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "HouseholdMemberModel": {
        "mappings": {
          "id": "members.id",
          "householdId": "members.householdId",
          "householdClientReferenceId": "__context:HouseholdClientReferenceId",
          "individualId": "members.individualId",
          "individualClientReferenceId":
              "__ref:IndividualModel.clientReferenceId",
          "isHeadOfHousehold": "__value:false",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "name":
                "__concatName:beneficiaryDetails.nameOfIndividual,beneficiaryDetails.familyname",
            "gender": "beneficiaryDetails.gender",
            "dateOfBirth": "beneficiaryDetails.dobPicker",
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            "beneficiaryId": "beneficiaryDetails.beneficiaryId"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
    }
  },
  "indirectBulkDelivery": {
    "models": {
      "TaskModel": {
        "listSource": "__context:futureDoses",
        "skipFirst": 0,
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:projectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__context:ProjectBeneficiaryClientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:DELIVERED",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "resources": "list:TaskResourceModel",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "DeliveryDetails.latLng[0]",
            "longitude": "DeliveryDetails.latLng[1]",
            "locationAccuracy": "DeliveryDetails.latLng[2]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "doseIndex": "__listItem:id",
            "cycleIndex": "__context:cycleIndex",
            "deliveryStrategy": "__listItem:deliveryStrategy",
            "householdClientReferenceId":
                "__context:HouseholdClientReferenceId",
            "memberCount": "__context:memberCount",
            "childrenCount": "__context:childrenCount",
            "householdLatitude": "__context:householdLatitude",
            "householdLongitude": "__context:householdLongitude",
            "householdLocationAccuracy": "__context:householdLocationAccuracy",
            "individualClientReferenceId":
                "__context:individualClientReferenceId",
            "beneficiaryId": "__context:beneficiaryId",
            "childName": "__context:childName",
            "ageInMonths": "__context:ageInMonths",
            "gender": "__context:gender",
            "headName": "__context:headName",
            "headMobileNumber": "__context:headMobileNumber",
            "headGender": "__context:headGender",
            "headIndividualClientReferenceId":
                "__context:headIndividualClientReferenceId",
            "householdMembers": "__context:householdMembers"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        },
        "listMappings": {
          "TaskResourceModel": {
            // Mirror the direct delivery's resourceCard so future indirect doses
            // carry the same productVariantId as what was just administered
            // (e.g., SPAQ1 vs SPAQ2 by age) instead of a hardcoded doseCriteria[0].
            "listSource": "DeliveryDetails.resourceCard",
            "mappings": {
              "clientReferenceId": "__generate:uuid",
              "taskId": "taskId",
              "productVariantId":
                  "DeliveryDetails.resourceCard.resourceDelivered.productId",
              "quantity": "__value:1",
              "isDelivered": "__value:true",
              "deliveryComment": "DeliveryDetails.deliveryComment",
              "nonRecoverableError": "error.nonRecoverable",
              "taskclientReferenceId": "__ref:TaskModel.clientReferenceId",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit"
            }
          }
        }
      }
    }
  },
  "delivery": {
    "fallbackModel": "TaskModel",
    "models": {
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:projectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__context:ProjectBeneficiaryClientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:ADMINISTRATION_SUCCESS",
          // todo: need to update later for multiround campaign
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "resources": "list:TaskResourceModel",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "DeliveryDetails.latLng[0]",
            "longitude": "DeliveryDetails.latLng[1]",
            "locationAccuracy": "DeliveryDetails.latLng[2]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "doseIndex": "__context:doseIndex",
            "cycleIndex": "__context:cycleIndex",
            "deliveryStrategy": "__context:deliveryStrategy",
            "householdClientReferenceId":
                "__context:HouseholdClientReferenceId",
            "memberCount": "__context:memberCount",
            "childrenCount": "__context:childrenCount",
            "householdLatitude": "__context:householdLatitude",
            "householdLongitude": "__context:householdLongitude",
            "householdLocationAccuracy": "__context:householdLocationAccuracy",
            "individualClientReferenceId":
                "__context:individualClientReferenceId",
            "beneficiaryId": "__context:beneficiaryId",
            "childName": "__context:childName",
            "ageInMonths": "__context:ageInMonths",
            "gender": "__context:gender",
            "headName": "__context:headName",
            "headMobileNumber": "__context:headMobileNumber",

            /// One task per household, so the head and the registered
            /// members are copied here for the distribution report.
            /// householdMembers is JSON array text built by
            /// fn:householdMembersForTask (the non-head members).
            "headGender": "__context:headGender",
            "headIndividualClientReferenceId":
                "__context:headIndividualClientReferenceId",
            "householdMembers": "__context:householdMembers",

            /// One GS1 barcode per ITN handed over, captured by the scanner
            /// field on the DeliveryDetails page. TaskResourceModel carries
            /// only an aggregate quantity and has no per-unit column, so the
            /// serials live here instead - the same approach the stock flow
            /// already uses for its own "scanResource". additionalFields is
            /// serialised along with the rest of the task by the oplog, so
            /// this syncs without any change to sync_service.
            "scanResource": "DeliveryDetails.scanner"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        },
        "listMappings": {
          "TaskResourceModel": {
            "listSource": "DeliveryDetails.resourceCard",
            "mappings": {
              "id": "id",
              "clientReferenceId": "__generate:uuid",
              "taskId": "taskId",
              "productVariantId":
                  "DeliveryDetails.resourceCard.resourceDelivered.productId",
              "quantity": "DeliveryDetails.resourceCard.quantityDistributed",
              "isDelivered": "__value:true",
              "deliveryComment": "DeliveryDetails.deliveryComment",
              "nonRecoverableError": "error.nonRecoverable",
              "taskclientReferenceId": "__ref:TaskModel.clientReferenceId",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      }
    }
  },
  "ineligibleConfig": {
    "fallbackModel": "TaskModel",
    "models": {
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:projectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__context:ProjectBeneficiaryClientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:INELIGIBLE",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "address.latLng[0]",
            "longitude": "address.latLng[1]",
            "locationAccuracy": "address.latLng[1]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "doseIndex": "__context:doseIndex",
            "cycleIndex": "__context:cycleIndex",
            "householdClientReferenceId":
                "__context:HouseholdClientReferenceId",
            "memberCount": "__context:memberCount",
            "individualClientReferenceId":
                "__context:individualClientReferenceId",
            "beneficiaryId": "__context:beneficiaryId",
            "childName": "__context:childName",
            "ageInMonths": "__context:ageInMonths",
            "gender": "__context:gender",
            "headName": "__context:headName",
            "headMobileNumber": "__context:headMobileNumber"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  "unableToDeliverConfig": {
    "fallbackModel": "TaskModel",
    "models": {
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:projectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__context:ProjectBeneficiaryClientReferenceId",
          "createdBy": "__context:userId",
          "status": "unableToDeliver.reason",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "unableToDeliver.latLng[0]",
            "longitude": "unableToDeliver.latLng[1]",
            "locationAccuracy": "unableToDeliver.latLng[2]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "doseIndex": "__context:doseIndex",
            "cycleIndex": "__context:cycleIndex",
            "comment": "unableToDeliver.comment",
            "householdClientReferenceId":
                "__context:HouseholdClientReferenceId",
            "memberCount": "__context:memberCount",
            "individualClientReferenceId":
                "__context:individualClientReferenceId",
            "beneficiaryId": "__context:beneficiaryId",
            "childName": "__context:childName",
            "ageInMonths": "__context:ageInMonths",
            "gender": "__context:gender",
            "headName": "__context:headName",
            "headMobileNumber": "__context:headMobileNumber"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  "redose": {
    "fallbackModel": "TaskModel",
    "models": {
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:projectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__context:ProjectBeneficiaryClientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:VISITED",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "resources": "list:TaskResourceModel",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "__context:latitude",
            "longitude": "__context:longitude",
            "locationAccuracy": "__context:locationAccuracy",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "doseIndex": "__context:doseIndex",
            "cycleIndex": "__context:cycleIndex",
            "reasonForRedose": "RedoseDetails.reasonForRedose",
            "redoseComments": "RedoseDetails.redoseComments",
            "taskType": "__value:REDOSE",
            "householdClientReferenceId":
                "__context:HouseholdClientReferenceId",
            "memberCount": "__context:memberCount",
            "individualClientReferenceId":
                "__context:individualClientReferenceId",
            "beneficiaryId": "__context:beneficiaryId",
            "childName": "__context:childName",
            "ageInMonths": "__context:ageInMonths",
            "gender": "__context:gender",
            "headName": "__context:headName",
            "headMobileNumber": "__context:headMobileNumber"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        },
        "listMappings": {
          "TaskResourceModel": {
            "listSource": "RedoseDetails.resourceCard",
            "mappings": {
              "id": "id",
              "clientReferenceId": "__generate:uuid",
              "taskId": "taskId",
              "productVariantId":
                  "RedoseDetails.resourceCard.resourceDelivered.productId",
              "quantity": "RedoseDetails.resourceCard.quantityDistributed",
              "isDelivered": "__value:true",
              "deliveryComment": "__value:REDOSE",
              "nonRecoverableError": "error.nonRecoverable",
              "taskclientReferenceId": "__ref:TaskModel.clientReferenceId",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      }
    }
  },
  "stock": {
    "fallbackModel": "StockModel",
    "multiEntityField": "stockDetails.productdetail",
    "models": {
      "StockModel": {
        // Keep the return input available to quantity mappings without
        // copying it to additionalFields through the fallback model.
        "fallbackExcludedFields": ["quantityReturned"],
        "mappings": {
          "id": "stockDetails.id",
          "clientReferenceId": "__generate:uuid",
          "facilityId": "warehouseDetails.facilityToWhich",
          "productVariantId": "stockDetails.productdetail.id",
          "referenceId": "__context:projectId",
          "referenceIdType": "__value:PROJECT",
          // Always saved in pieces. stockUnit (fn:stockEntryUnit) is the unit
          // the quantity was typed in: typed in BALES, the product details
          // page's read-only <field>Pieces row (bales x 50) is saved; typed in
          // PIECES, the field itself. The key is "<stockEntryType> <stockUnit>"
          // - __concatName skips an empty part, so a config that sends no
          // stockUnit gets just "<stockEntryType>" and saves the typed field
          // as before, instead of matching no case (which throws and drops
          // the whole StockModel).
          // A return adds a third part, the unit picked on the page
          // (returnUnit, empty for every other type), and that decides:
          // "RETURNED <stockUnit> BALES" saves the Pieces row. A config
          // without returnUnit gets "RETURNED <stockUnit>" as before.
          "quantity":
              "__switch:__concatName:__context:stockEntryType,__context:stockUnit,stockProductDetails.returnUnit:{"
                  "RECEIPT BALES:stockProductDetails.quantityReceivedPieces,"
                  "RECEIPT PIECES:stockProductDetails.quantityReceived,"
                  "RECEIPT:stockProductDetails.quantityReceived,"
                  "RETURNED BALES BALES:stockProductDetails.quantityReturnedPieces,"
                  "RETURNED PIECES BALES:stockProductDetails.quantityReturnedPieces,"
                  "RETURNED BALES PIECES:stockProductDetails.quantityReturned,"
                  "RETURNED PIECES PIECES:stockProductDetails.quantityReturned,"
                  "RETURNED BALES:stockProductDetails.quantityReturnedPieces,"
                  "RETURNED PIECES:stockProductDetails.quantityReturned,"
                  "RETURNED:stockProductDetails.quantityReturned,"
                  "ISSUED BALES:stockProductDetails.quantitySentPieces,"
                  "ISSUED PIECES:stockProductDetails.quantitySent,"
                  "ISSUED:stockProductDetails.quantitySent,"
                  "DAMAGED BALES:stockProductDetails.quantityDamagedPieces,"
                  "DAMAGED PIECES:stockProductDetails.quantityDamaged,"
                  "DAMAGED:stockProductDetails.quantityDamaged,"
                  "LOSS BALES:stockProductDetails.quantityLostPieces,"
                  "LOSS PIECES:stockProductDetails.quantityLost,"
                  "LOSS:stockProductDetails.quantityLost}",
          "wayBillNumber": "stockProductDetails.wayBillNumber",
          "transactionType": "__context:transactionType",
          "transactionReason":
              "__switch:__context:stockEntryType:{RECEIPT:__value:RECEIVED,RETURNED:__value:RETURNED,ISSUED:__value:ISSUED,DAMAGED:stockProductDetails.transactionReason,LOSS:stockProductDetails.natureOfLoss}",
          "transactingPartyId": "stockDetails.transactingPartyId",
          "senderId":
              "__switch:__context:senderPartyType:{STAFF:__context:loggedInUserUuid,default:stockDetails.facilityFromWhich}",
          "senderType":
              "__switch:__context:senderPartyType:{STAFF:__value:STAFF,default:__value:WAREHOUSE}",
          "receiverId":
              "__switch:__context:receiverPartyType:{STAFF:__context:teamCode,default:warehouseDetails.facilityToWhich}",
          "receiverType":
              "__switch:__context:receiverPartyType:{STAFF:__value:STAFF,default:__value:WAREHOUSE}",
          "nonRecoverableError": "errors.nonRecoverable",
          "tenantId": "__context:tenantId",
          "campaignNumber": "__context:selectedProject.referenceID",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "sku": "stockDetails.productdetail.sku",
            "expiryDate": "stockProductDetails.expiryDate",
            "comments": "__context.comment",
            "transportType": "stockDetails.transportType",
            "vehicleNumber": "stockDetails.vehicleNumber",
            "deliveryTeam": "stockDetails.deliveryTeam",
            "wayBillNumber": "stockProductDetails.wayBillNumber",
            "mrnNumber": "__context:mrnNumber",
            // The delivery team member's user name (action data
            // fn:getStockTeamName), so the transaction screens can show a
            // name for a STAFF party instead of the user uuid. Blank for
            // warehouse-to-warehouse records, and a blank value is not saved.
            "deliveryTeamName": "__context:deliveryTeamName",
            "stockEntryType": "__context:stockEntryType",
            // How the quantity was typed: BALES or PIECES - on a return, the
            // unit picked on the page (returnUnit), otherwise stockUnit.
            // quantity itself is always pieces (see above).
            "stockUnit":
                "__switch:stockProductDetails.returnUnit:{BALES:__value:BALES,PIECES:__value:PIECES,default:__context:stockUnit}",
            // The pieces figure for a return. ALWAYS present and always
            // equal to StockModel.quantity - it repeats the switch the
            // top-level quantity uses, so the two cannot disagree.
            //
            // Mapped explicitly rather than left to the fallback model,
            // which swept the read-only quantityReturnedPieces form control
            // into additionalFields. That control is gated by a
            // visibilityCondition, and whether its value survived depended
            // on whether the user had toggled the unit - so the saved field
            // was wrong in both directions: a BALES return saved no pieces
            // value at all, while a return switched BALES -> PIECES saved
            // 50x the typed amount (75 pieces shipped as 3750). The
            // top-level quantity was correct throughout, which is why this
            // mirrors it rather than reading the control directly.
            "quantityReturnedPieces":
                "__switch:__concatName:__context:stockEntryType,__context:stockUnit,stockProductDetails.returnUnit:{"
                    "RETURNED BALES BALES:stockProductDetails.quantityReturnedPieces,"
                    "RETURNED PIECES BALES:stockProductDetails.quantityReturnedPieces,"
                    "RETURNED BALES PIECES:stockProductDetails.quantityReturned,"
                    "RETURNED PIECES PIECES:stockProductDetails.quantityReturned,"
                    "RETURNED BALES:stockProductDetails.quantityReturnedPieces,"
                    "RETURNED PIECES:stockProductDetails.quantityReturned,"
                    "RETURNED:stockProductDetails.quantityReturned,"
                    "default:__value:null}",
            "primaryRole": "__context:primaryRole",
            "secondaryRole": "__context:secondaryRole",
            // A __switch with no matching case and no `default` throws, and
            // mapFormToEntities aborts the whole model on a throw - so a
            // RECEIPT (the only stockEntryType absent here) produced no
            // StockModel at all. The executor's multi-entity branch swallows
            // that exception, so receiving stock looked like it succeeded:
            // the MRN was issued and the success screen shown, with nothing
            // written. What RECEIPT must not resolve to is IN_TRANSIT - that
            // is what the incomingTransactions query filters on, and received
            // stock has by definition already arrived.
            "status":
                "__switch:__context:stockEntryType:{ISSUED:__value:IN_TRANSIT,RETURNED:__value:IN_TRANSIT,LOSS:__value:LOST,DAMAGED:__value:DAMAGED,default:__value:RECEIVED}",
            "scanResource": "stockProductDetails.scanResource",
            "quantityWastage": "stockProductDetails.quantityWastage",
            "quantityPartialUsed": "stockProductDetails.quantityPartialUsed"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "dateOfEntry": "warehouseDetails.dateOfEntry"
        }
      },
    }
  },
  "stockReceipt": {
    "fallbackModel": "StockModel",
    "models": {
      "StockModel": {
        "mappings": {
          "id": "stockReceiptDetails.id",
          "clientReferenceId": "__generate:uuid",
          "facilityId": "__context:userFacilityId",
          "productVariantId": "__context:productVariantId",
          "referenceId": "__context:projectId",
          "referenceIdType": "__value:PROJECT",
          // A registrar or distributor (receiptUnit PIECES) types the pieces
          // they received on the Accept screen, and that is saved; everyone
          // else accepts the dispatched quantity as sent. A config without
          // receiptUnit falls to the dispatched quantity, as before.
          "quantity":
              "__switch:__context:receiptUnit:{PIECES:stockReceiptDetails.quantityReceived,default:__context:quantity}",
          "wayBillNumber": "stockReceiptDetails.wayBillNumber",
          "transactionType": "__context:transactionType",
          "transactionReason": "__value:RECEIVED",
          "campaignNumber": "__context:selectedProject.referenceID",
          "senderId": "__context:senderFacilityId",
          "senderType": "__value:WAREHOUSE",
          "receiverId": "__context:userFacilityId",
          "receiverType": "__value:WAREHOUSE",
          "nonRecoverableError": "errors.nonRecoverable",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "sku": "__context:sku",
            "expiryDate": "stockReceiptDetails.expiryDate",
            "comments": "__context.comment",
            "mrnNumber": "__context:mrnNumber",
            "wayBillNumber": "stockReceiptDetails.wayBillNumber",
            "stockEntryType": "__context:stockEntryType",
            "primaryRole": "__context:primaryRole",
            "secondaryRole": "__context:secondaryRole"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "dateOfEntry": "__value:DATETIME.NOW"
        }
      },
    }
  },
  "stockReject": {
    "fallbackModel": "StockModel",
    "models": {
      "StockModel": {
        "mappings": {
          "clientReferenceId": "__generate:uuid",
          "facilityId": "__context:userFacilityId",
          "productVariantId": "__context:productVariantId",
          "referenceId": "__context:projectId",
          "referenceIdType": "__value:PROJECT",
          "quantity": "__context:quantity",
          "campaignNumber": "__context:selectedProject.referenceID",
          "wayBillNumber": "stockReceiptDetails.wayBillNumber",
          "transactionType": "__value:DISPATCHED",
          "transactionReason": "__value:null",
          "senderId": "__context:senderFacilityId",
          "senderType": "__value:WAREHOUSE",
          "receiverId": "__context:receiverFacilityId",
          "receiverType": "__value:WAREHOUSE",
          "nonRecoverableError": "errors.nonRecoverable",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "sku": "__context:sku",
            "expiryDate": "stockReceiptDetails.expiryDate",
            "comments": "__context:comment",
            "mrnNumber": "__context:mrnNumber",
            "stockEntryType": "__context:stockEntryType",
            "primaryRole": "__context:primaryRole",
            "secondaryRole": "__context:secondaryRole"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "dateOfEntry": "__value:DATETIME.NOW"
        }
      },
    }
  },
  "stockLessExcess": {
    "fallbackModel": "StockModel",
    "models": {
      "StockModel": {
        "mappings": {
          "clientReferenceId": "__generate:uuid",
          "facilityId": "warehouseDetails.facilityToWhich",
          "productVariantId": "lessExcessDetails.productVariant.id",
          "referenceId": "__context:projectId",
          "referenceIdType": "__value:PROJECT",
          "quantity": "lessExcessDetails.quantity",
          "campaignNumber": "__context:selectedProject.referenceID",
          "transactionType": "__value:RECEIVED",
          "transactionReason": "lessExcessDetails.reasonForLessExcess",
          "senderId":
              "__switch:lessExcessDetails.facilityFromWhich:{DELIVERY_TEAM:__context:loggedInUserUuid,default:lessExcessDetails.facilityFromWhich}",
          "senderType":
              "__switch:lessExcessDetails.facilityFromWhich:{DELIVERY_TEAM:__value:STAFF,default:__value:WAREHOUSE}",
          "receiverId": "warehouseDetails.facilityToWhich",
          "receiverType": "__value:WAREHOUSE",
          "nonRecoverableError": "errors.nonRecoverable",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "sku": "lessExcessDetails.productVariant.sku",
            "mrnNumber": "__context:mrnNumber",
            "stockEntryType": "__context:stockEntryType",
            "adjustmentReason": "lessExcessDetails.reasonForLessExcess"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "dateOfEntry": "warehouseDetails.dateOfEntry"
        }
      }
    }
  },
  "stockReconciliation": {
    "fallbackModel": "StockReconciliationModel",
    "models": {
      "StockReconciliationModel": {
        "mappings": {
          "id": "stockRecon.id",
          "clientReferenceId": "__generate:uuid",
          "facilityId": "stockRecon.stockReconciliationCard.facilityId",
          "productVariantId":
              "stockRecon.stockReconciliationCard.productVariantId",
          "referenceId": "__context:projectId",
          "referenceIdType": "__value:PROJECT",
          "physicalCount": "stockRecon.manualCount",
          "calculatedCount":
              "stockRecon.stockReconciliationCard.stockMetrics.stockInHand",
          "commentsOnReconciliation": "stockRecon.comments",
          "dateOfReconciliation": "__value:DATETIME.NOW",
          "nonRecoverableError": "errors.nonRecoverable",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": {
            "stockReceived":
                "stockRecon.stockReconciliationCard.stockMetrics.stockReceived",
            "stockIssued":
                "stockRecon.stockReconciliationCard.stockMetrics.stockIssued",
            "stockReturned":
                "stockRecon.stockReconciliationCard.stockMetrics.stockReturned",
            "stockLost":
                "stockRecon.stockReconciliationCard.stockMetrics.stockLost",
            "stockDamaged":
                "stockRecon.stockReconciliationCard.stockMetrics.stockDamaged",
            "stockExcess":
                "stockRecon.stockReconciliationCard.stockMetrics.stockExcess",
            "stockLess":
                "stockRecon.stockReconciliationCard.stockMetrics.stockLess",
            "stockInHand":
                "stockRecon.stockReconciliationCard.stockMetrics.stockInHand"
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      }
    }
  },
  "complaintRegistration": {
    "fallbackModel": "PgrServiceModel",
    "models": {
      "PgrServiceModel": {
        "mappings": {
          "clientReferenceId": "__generate:uuid", // referenceId in code
          "tenantId": "__context:tenantId",
          "serviceCode": "complaintType.complaintType",
          "description": "complaintDetails.complaintDescription",
          "source": "__value:mobile",
          "applicationStatus": "__value:CREATED",
          "user": {
            "tenantId": "__context:tenantId",
            "clientReferenceId": "__generate:uuid",
            "complaintClientReferenceId":
                "__ref:PgrServiceModel.clientReferenceId",
            "name": "complaintDetails.name",
            "mobileNumber": "complaintDetails.contactNumber",
            "auditDetails": "__generate:audit",
            "clientAuditDetails": "__generate:clientAudit",
            "uuid": "__context:userId",
            "userName": "__context:userId",
            "type": "__value:EMPLOYEE"
          },
          "address": {
            "relatedClientReferenceId":
                "__ref:PgrServiceModel.clientReferenceId",
            "addressLine1": "locationDetails.addressLine1",
            "addressLine2": "locationDetails.addressLine2",
            "landmark": "locationDetails.landmark",
            "pincode": "locationDetails.pincode",
            "type": "locationDetails.typeOfAddress",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:selectedBoundaryName",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "auditDetails": "__generate:audit",
          "additionalDetail": {
            "supervisorName": "complaintDetails.supervisorName",
            "supervisorContactNumber":
                "complaintDetails.supervisorContactNumber",
            "otherComplaintDescription": "complaintType.otherReason"
          },
          "clientAuditDetails": "__generate:clientAudit"
        }
      }
    }
  },
  "closeHouseholdRegistration": {
    "fallbackModel": "HouseholdModel",
    // fallback model to map form values which are not mapped to any field
    "models": {
      "HouseholdModel": {
        "mappings": {
          "id": "housing.id",
          "memberCount": "__value: 1",
          "latitude": "closeHouseholdDetails.latLng[0]",
          "longitude": "closeHouseholdDetails.latLng[1]",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId":
                "__ref:HouseholdModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "closeHouseholdDetails.latLng[0]",
            "longitude": "closeHouseholdDetails.latLng[1]",
            "locationAccuracy": "closeHouseholdDetails.latLng[2]",
            "addressLine1": "beneficiaryLocation.addressLine1",
            "addressLine2": "addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "type": "__value:PERMANENT",
            "boundaryType": "address.boundaryType",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
            },
            "boundary": "address.boundary",
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "householdType": "__context:householdType",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "additionalFields": {
            "firstName": "closeHouseholdDetails.headName",
            "date": "closeHouseholdDetails.date",
            "familyName": "closeHouseholdDetails.familyname",
          }
        }
      },
      "IndividualModel": {
        "mappings": {
          "id": "personalDetails.id",
          "individualId": "personalDetails.individualId",
          "userId": "personalDetails.userId",
          "userUuid": "personalDetails.uuid",
          "altContactNumber": "contactInfo.altContact",
          "email": "contactInfo.email",
          "fatherName": "family.fatherName",
          "husbandName": "family.husbandName",
          "photo": "personalDetails.photo",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "name": {
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            "givenName": "closeHouseholdDetails.headName",
            "familyName": "closeHouseholdDetails.familyname",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
            "additionalFields": {"lastName": "closeHouseholdDetails.lastName"},
          },
          "bloodGroup": "health.bloodGroup",
          "gender": "beneficiaryDetails.gender",
          "address": "list:AddressModel",
          "identifiers": "list:IdentifierModel",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "boundaryCode": "__context:boundary.code",
        },
        "listMappings": {
          "IdentifierModel": {
            "mappings": {
              "id": "id",
              // Still a hard-coded DEFAULT + uuid, so a closed household shows
              // a 36-char uuid on the search card where a normally-registered
              // one shows its short Beneficiary ID.
              //
              // Switching this to the registration configs'
              // "listSource": "__context:identifierEntries" is necessary but
              // NOT sufficient: the hidden `identifiers` idPopulator it would
              // read is built from `availableIDs` during the first form build,
              // while LOAD_UNIQUE_ID_POOL only runs in a post-frame callback
              // afterwards - so the form has already settled on DEFAULT by the
              // time the pool id exists, and the mapping faithfully carries
              // that DEFAULT through. The id has to be resolved after the pool
              // load (e.g. at submit time off __context:latestBeneficiaryId)
              // before this mapping is worth changing.
              "identifierType": "__value:DEFAULT",
              "identifierId": "__generate:uuid",

              // "identifierType": "closeHouseholdDetails.identifiers[0]",
              // "identifierId": "closeHouseholdDetails.identifiers[1]",

              // "identifierType": "__value:UNIQUE_BENEFICIARY_ID",
              // "identifierId": "__context:latestBeneficiaryId[1]",

              "boundaryCode": "__context:selectedBoundaryCode",
              "nonRecoverableError": "error.nonRecoverable",
              "individualClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "clientReferenceId": "__generate:uuid",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          },
          "AddressModel": {
            "mappings": {
              "id": "address.id",
              "boundaryCode": "__context:selectedBoundaryCode",
              "relatedClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "doorNo": "address.doorNo",
              "latitude": "closeHouseholdDetails.latLng[0]",
              "longitude": "closeHouseholdDetails.latLng[1]",
              "locationAccuracy": "closeHouseholdDetails.latLng[2]",
              "addressLine1": "beneficiaryLocation.addressLine1",
              "addressLine2": "addressLine2",
              "landmark": "address.landmark",
              "city": "address.city",
              "type": "__value:PERMANENT",
              "pincode": "address.pincode",
              "buildingName": "address.buildingName",
              "street": "address.street",
              "boundaryType": "address.boundaryType",
              "locality": {
                "code": "__context:selectedBoundaryCode",
                "name": "__context:boundary.name",
                "nonRecoverableError": "address.nonRecoverable",
                "tenantId": "__context:tenantId",
                "rowVersion": "meta.rowVersion",
              },
              "boundary": "address.boundary",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      },
      "ProjectBeneficiaryModel": {
        "mappings": {
          "id": "beneficiaryDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "tenantId": "__context:tenantId",
          "beneficiaryId": "beneficiaryDetails.beneficiaryId",
          "tag": "closeHouseholdDetails.scanner",
          "beneficiaryClientReferenceId":
              "__switch:__context:beneficiaryType:{INDIVIDUAL:__ref:IndividualModel.clientReferenceId,HOUSEHOLD:__ref:HouseholdModel.clientReferenceId}",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "rowVersion": "meta.rowVersion",
          "dateOfRegistration": "__value:DATETIME.NOW",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "HouseholdMemberModel": {
        "mappings": {
          "id": "members.id",
          "householdId": "members.householdId",
          "householdClientReferenceId":
              "__ref:HouseholdModel.clientReferenceId",
          "individualId": "members.individualId",
          "individualClientReferenceId":
              "__ref:IndividualModel.clientReferenceId",
          "isHeadOfHousehold": "__value: true",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",

          /// Note: Generate uuid
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__ref:ProjectBeneficiaryModel.clientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:CLOSED_HOUSEHOLD",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "closeHouseholdDetails.latLng[0]",
            "longitude": "closeHouseholdDetails.latLng[1]",
            "locationAccuracy": "closeHouseholdDetails.latLng[2]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "firstName": "closeHouseholdDetails.headName",
            "familyName": "closeHouseholdDetails.familyname",
            "householdClientReferenceId": "__ref:HouseholdModel.clientReferenceId",
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  // Entity shape copied from "closeHouseholdRegistration" above (same complete
  // set: Household/Individual placeholder/Identifier placeholder/Address/
  // HouseholdMember/ProjectBeneficiary/Task with status CLOSED_HOUSEHOLD), so
  // a declined-consent household is never left without the entities the
  // isEdit reopen path already expects to find and update. Sourced from our
  // own "beneficiaryLocation"/"caregiverConsent" pages instead of
  // CLOSEHOUSEHOLD.json's "closeHouseholdDetails" page. The consent page
  // collects the head name when consent is declined.
  "householdConsentDeclinedRegistration": {
    "fallbackModel": "HouseholdModel",
    "models": {
      "HouseholdModel": {
        "mappings": {
          "id": "housing.id",
          "memberCount": "__value: 1",
          "latitude": "beneficiaryLocation.latLng[0]",
          "longitude": "beneficiaryLocation.latLng[1]",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId":
                "__ref:HouseholdModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "beneficiaryLocation.latLng[0]",
            "longitude": "beneficiaryLocation.latLng[1]",
            "locationAccuracy": "beneficiaryLocation.latLng[2]",
            "addressLine1": "beneficiaryLocation.addressLine1",
            "addressLine2": "addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "type": "__value:PERMANENT",
            "boundaryType": "address.boundaryType",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
            },
            "boundary": "address.boundary",
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "householdType": "__context:householdType",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "additionalFields": {
            "firstName": "caregiverConsent.firstName",
            "caregiverConsent": "caregiverConsent.consentToParticipate",
            "familyName": "caregiverConsent.lastName",
          }
        }
      },
      "IndividualModel": {
        "mappings": {
          "id": "personalDetails.id",
          "individualId": "personalDetails.individualId",
          "userId": "personalDetails.userId",
          "userUuid": "personalDetails.uuid",
          "altContactNumber": "contactInfo.altContact",
          "email": "contactInfo.email",
          "fatherName": "family.fatherName",
          "husbandName": "family.husbandName",
          "photo": "personalDetails.photo",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "name": {
            "individualClientReferenceId":
                "__ref:IndividualModel.clientReferenceId",
            "givenName": "caregiverConsent.firstName",
            "familyName": "caregiverConsent.lastName",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit",
          },
          "bloodGroup": "health.bloodGroup",
          "gender": "beneficiaryDetails.gender",
          "address": "list:AddressModel",
          "identifiers": "list:IdentifierModel",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "boundaryCode": "__context:boundary.code",
        },
        "listMappings": {
          "IdentifierModel": {
            "mappings": {
              "id": "id",
              "identifierType": "__value:DEFAULT",
              "identifierId": "__generate:uuid",
              "boundaryCode": "__context:selectedBoundaryCode",
              "nonRecoverableError": "error.nonRecoverable",
              "individualClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "clientReferenceId": "__generate:uuid",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          },
          "AddressModel": {
            "mappings": {
              "id": "address.id",
              "boundaryCode": "__context:selectedBoundaryCode",
              "relatedClientReferenceId":
                  "__ref:IndividualModel.clientReferenceId",
              "doorNo": "address.doorNo",
              "latitude": "beneficiaryLocation.latLng[0]",
              "longitude": "beneficiaryLocation.latLng[1]",
              "locationAccuracy": "beneficiaryLocation.latLng[2]",
              "addressLine1": "beneficiaryLocation.addressLine1",
              "addressLine2": "addressLine2",
              "landmark": "address.landmark",
              "city": "address.city",
              "type": "__value:PERMANENT",
              "pincode": "address.pincode",
              "buildingName": "address.buildingName",
              "street": "address.street",
              "boundaryType": "address.boundaryType",
              "locality": {
                "code": "__context:selectedBoundaryCode",
                "name": "__context:boundary.name",
                "nonRecoverableError": "address.nonRecoverable",
                "tenantId": "__context:tenantId",
                "rowVersion": "meta.rowVersion",
              },
              "boundary": "address.boundary",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion",
              "clientAuditDetails": "__generate:clientAudit",
              "auditDetails": "__generate:audit",
            }
          }
        }
      },
      "ProjectBeneficiaryModel": {
        "mappings": {
          "id": "beneficiaryDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "tenantId": "__context:tenantId",
          "beneficiaryId": "beneficiaryDetails.beneficiaryId",
          "beneficiaryClientReferenceId":
              "__switch:__context:beneficiaryType:{INDIVIDUAL:__ref:IndividualModel.clientReferenceId,HOUSEHOLD:__ref:HouseholdModel.clientReferenceId}",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "rowVersion": "meta.rowVersion",
          "dateOfRegistration": "__value:DATETIME.NOW",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "HouseholdMemberModel": {
        "mappings": {
          "id": "members.id",
          "householdId": "members.householdId",
          "householdClientReferenceId":
              "__ref:HouseholdModel.clientReferenceId",
          "individualId": "members.individualId",
          "individualClientReferenceId":
              "__ref:IndividualModel.clientReferenceId",
          "isHeadOfHousehold": "__value: true",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "additionalFields": "additionalInfo.fields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
        }
      },
      "TaskModel": {
        "mappings": {
          "id": "taskDetails.id",
          "projectId": "__context:beneficiaryProjectId",
          "projectBeneficiaryId": "taskDetails.projectBeneficiaryId",
          "projectBeneficiaryClientReferenceId":
              "__ref:ProjectBeneficiaryModel.clientReferenceId",
          "createdBy": "__context:userId",
          "status": "__value:CLOSED_HOUSEHOLD",
          "nonRecoverableError": "errors.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "rowVersion": "meta.rowVersion",
          "plannedStartDate": "taskDetails.plannedStartDate",
          "plannedEndDate": "taskDetails.plannedEndDate",
          "actualStartDate": "taskDetails.actualStartDate",
          "actualEndDate": "taskDetails.actualEndDate",
          "createdDate": "__generate:timestamp",
          "address": {
            "id": "address.id",
            "relatedClientReferenceId": "__ref:TaskModel.clientReferenceId",
            "doorNo": "address.doorNo",
            "latitude": "beneficiaryLocation.latLng[0]",
            "longitude": "beneficiaryLocation.latLng[1]",
            "locationAccuracy": "beneficiaryLocation.latLng[2]",
            "addressLine1": "address.addressLine1",
            "addressLine2": "address.addressLine2",
            "landmark": "address.landmark",
            "city": "address.city",
            "type": "__value:PERMANENT",
            "pincode": "address.pincode",
            "buildingName": "address.buildingName",
            "street": "address.street",
            "boundaryType": "address.boundaryType",
            "boundary": "address.boundary",
            "locality": {
              "code": "__context:selectedBoundaryCode",
              "name": "__context:boundary.name",
              "nonRecoverableError": "address.nonRecoverable",
              "tenantId": "__context:tenantId",
              "rowVersion": "meta.rowVersion"
            },
            "nonRecoverableError": "address.nonRecoverable",
            "tenantId": "__context:tenantId",
            "rowVersion": "meta.rowVersion",
            "clientAuditDetails": "__generate:clientAudit",
            "auditDetails": "__generate:audit"
          },
          "additionalFields": {
            "firstName": "caregiverConsent.firstName",
            "familyName": "caregiverConsent.lastName",
            "householdClientReferenceId": "__ref:HouseholdModel.clientReferenceId",
          },
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  "referralCreation": {
    "fallbackModel": "HFReferralModel",
    "models": {
      "HFReferralModel": {
        "mappings": {
          "localityCode": "__context:selectedBoundaryCode",
          "id": "referralDetails.id",
          "tenantId": "__context:tenantId",
          "name": "referralDetails.nameOfChild",
          "projectId": "__context:projectId",
          "projectFacilityId": "facilityDetails.evaluationFacility",
          "symptomSurveyId": "referralDetails.symptomSurveyId",
          "beneficiaryId": "referralDetails.beneficiaryId",
          "referralCode": "referralDetails.referralCode",
          "nationalLevelId": "referralDetails.nationalLevelId",
          "symptom":
              "__switch:navigation.isEdit:{true:navigation.referralSymptom,default:referralDetails.referralReason}",
          "nonRecoverableError": "referralDetails.nonRecoverable",
          "clientReferenceId":
              "__switch:navigation.isEdit:{true:navigation.clientReferenceId,default:__generate:uuid}",
          "rowVersion":
              "__switch:navigation.isEdit:{true:navigation.rowVersion,default:meta.rowVersion}",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "additionalFields": {
            // Static field mappings
            "boundaryCode": "facilityDetails.administrativeUnit",
            "referralCycle": "referralDetails.referralCycle",
            "gender": "referralDetails.gender",
            "ageInMonths": "referralDetails.ageInMonths",
            "nameOfReferral": "referralDetails.nameOfChild",
            "dateOfEvaluation": "facilityDetails.dateOfEvaluation",
            "referredBy": "facilityDetails.referredByKey",
            "hfCoordinator": "facilityDetails.hfCoordinator",
            // Checklist fields from side effect pages (sideEffectSick, sideEffectFever,
            // sideEffectFromCurrentCycle, sideEffectFromPreviousCycle) are automatically
            // captured as unmapped fields and merged into additionalFields via fallbackModel.
          }
        }
      }
    },
  },
  "referralBeneficaryCreate": {
    "fallbackModel": "HFReferralModel",
    "models": {
      "HFReferralModel": {
        "mappings": {
          "tenantId": "__context:tenantId",
          "projectId": "__context:projectId",
          "projectFacilityId":
              //"__switch:referBeneficiary.evaluationFacility:{Community Health Worker:__context:userUUID,default:referBeneficiary.evaluationFacility}"
              "__switch:referBeneficiary.healthFacility:{Community Health Worker:__context:userUUID,default:referBeneficiary.healthFacility}",
          "beneficiaryId": "__context:selectedIndividualIdentifierId",
          "referralCode": "__context:selectedIndividualClientReferenceId",
          "name": "__context:selectedIndividualName",
          "symptom":
              "__switch:__context:sourceFlow:{CHECKLIST:__context:referralReasons,default:referBeneficiary.referralReason}",
          "nonRecoverableError": "referral.nonRecoverable",
          "clientReferenceId": "__generate:uuid",
          "rowVersion": "meta.rowVersion",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit",
          "localityCode": "__context:selectedBoundaryCode",
          "additionalFields": {
            // Explicit field mappings matching ReferralReconEnums/ReferralReconAdditionalFields
            "boundaryCode": "facilityDetails.administrativeArea",
            "referredBy": "__context:userUUID",
            "referralComments": "referBeneficiary.referralComments",
            "nameOfReferral": "__context:selectedIndividualName",
            "referralCycle": "__context:cycleIndex",
            "gender": "__context:selectedIndividualGender",
            "ageInMonths": "__context:selectedIndividualAgeInMonths",
            "dateOfEvaluation": "__value:DATETIME.NOW",
            "ec1Value": "__context:ec1",
            "ec2Value": "__context:ec2",
            "ec3Value": "__context:ec3",
            "ec4Value": "__context:ec4",
            "ec5Value": "__context:ec5",
            // Referral reasons mapped from checklist: SICK for ec1=YES, FEVER for ec2=YES
            "referralReasons": "__context:referralReasons"
          }
        }
      }
    }
  },
  "markAttendancePresent": {
    "fallbackModel": "AttendanceLogModel",
    "models": {
      "AttendanceLogModel": {
        "mappings": {
          "clientReferenceId": "__generate:uuid",
          "tenantId": "__context:tenantId",
          "registerId": "__context:registerId",
          "individualId": "__context:individualId",
          "time": "__context:entryTime",
          "status": "__value:ACTIVE",
          "type": "__value:ENTRY",
          "uploadToServer": "__value:false",
          "rowVersion": "__value:1",
          "additionalDetails": "__context:additionalFields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  "attendanceLogSave": {
    "fallbackModel": "AttendanceLogModel",
    "multiEntityField": "attendanceLogs",
    "models": {
      "AttendanceLogModel": {
        "mappings": {
          "clientReferenceId": "__generate:uuid",
          "tenantId": "attendanceLogs.tenantId",
          "registerId": "attendanceLogs.registerId",
          "individualId": "attendanceLogs.individualId",
          "time": "attendanceLogs.entryTime",
          "status": "attendanceLogs.status",
          "type": "attendanceLogs.type",
          "uploadToServer": "attendanceLogs.uploadToServer",
          "rowVersion": "__value:1",
          "additionalDetails": "attendanceLogs.additionalFields",
          "clientAuditDetails": "__generate:clientAudit",
          "auditDetails": "__generate:audit"
        }
      }
    }
  },
  "attendanceLogSubmit": {
    "fallbackModel": "AttendanceLogModel",
    "multiEntityField": "attendanceLogs",
    "models": {
      "AttendanceLogModel": {
        "mappings": {
          "clientReferenceId": "attendanceLogs.uuid",
          "tenantId": "attendanceLogs.tenantId",
          "registerId": "attendanceLogs.registerId",
          "individualId": "attendanceLogs.individualId",
          "time": "attendanceLogs.entryTime",
          "status": "attendanceLogs.status",
          "type": "attendanceLogs.type",
          "uploadToServer": "__value:true",
          "rowVersion": "attendanceLogs.rowVersion",
          "additionalDetails": "attendanceLogs.additionalFields",
          "clientAuditDetails": "attendanceLogs.clientAudit",
          "auditDetails": "attendanceLogs.audit"
        }
      }
    }
  },
  "attendanceAttendeeStatusReset": {
    "fallbackModel": "AttendeeModel",
    "multiEntityField": "attendees",
    "models": {
      "AttendeeModel": {
        "mappings": {
          "id": "attendees.id",
          "tenantId": "attendees.tenantId",
          "registerId": "attendees.registerId",
          "individualId": "attendees.individualId",
          "enrollmentDate": "attendees.enrollmentDate",
          "denrollmentDate": "attendees.denrollmentDate",
          "name": "attendees.name",
          "rowVersion": "attendees.rowVersion",
          "status": "attendees.status",
          "tag": "attendees.tag",
          "nonRecoverableError": "attendees.nonRecoverableError",
          "additionalFields": "attendees.additionalFields",
          "auditDetails": "attendees.auditDetails",
          "clientAuditDetails": "attendees.clientAuditDetails"
        }
      }
    }
  }
};
