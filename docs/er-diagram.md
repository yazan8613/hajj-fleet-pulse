erDiagram
    COMPANY ||--o{ OFFICE : operates
    OFFICE ||--o{ PLAN_3NF : manages
    PLAN_TYPE ||--o{ PLAN_3NF : categorizes
    TRANSPORT_TYPE ||--o{ PLAN_3NF : defines
    PLAN_3NF ||--o{ PLAN_ZONE : has
    ZONE ||--o{ PLAN_ZONE : assigned_to
    COMPANY ||--o{ BUS_3NF : registers
    CARRIER ||--o{ BUS_3NF : classifies
    BUS ||--o{ BUS_PLAN : assigned_from_reference
    PLAN ||--o{ BUS_PLAN : assigned_to_reference
    BUS_3NF ||--o{ SILVER_POSITION : emits
    BUS_3NF ||--o{ MOB_BUS_RUN : forms_trajectory

    %% BUS and PLAN are staging/reference tables used by ref.bus_plan.
    %% BUS_3NF is the normalized fleet entity referenced by silver.position and mob.bus_run.
